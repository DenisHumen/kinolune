// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// OldDisk is a disk that was replaced earlier: it can be taken out.
type OldDisk struct {
	Device string `json:"device"`
	Model  string `json:"model,omitempty"`
	Serial string `json:"serial,omitempty"`
	Size   uint64 `json:"size,omitempty"`
}

// Health states of a pool.
const (
	HealthOK         = "ok"
	HealthDegraded   = "degraded"
	HealthRebuilding = "rebuilding"
	HealthUnknown    = "unknown"
	HealthChecking   = "checking" // both copies are compared, one may be older
	HealthDown       = "down"     // all disks are there, but it is not mounted
)

// Member states.
const (
	MemberOK         = "ok"
	MemberFailed     = "failed"
	MemberMissing    = "missing"
	MemberRebuilding = "rebuilding"
	MemberSpare      = "spare"
)

// Member is a disk of a pool.
type Member struct {
	Device string `json:"device,omitempty"`
	// Devid: btrfs' number of the device (what `btrfs replace` takes).
	Devid int    `json:"devid,omitempty"`
	State string `json:"state"`
	// Errors: read, write and checksum errors btrfs counted on it.
	Errors int `json:"errors,omitempty"`
}

// Health is how a pool is doing (DIST-017).
type Health struct {
	State string `json:"state"`
	// Rebuild: share of a running rebuild or replace done, 0–1; -1: none.
	Rebuild float64 `json:"rebuild"`
	// Interrupted: the last replacement of a disk was cut off and nothing
	// fills the new disk; it has to be started again (BUG-396).
	Interrupted bool `json:"interrupted,omitempty"`
	// OneCopy: all disks are there, but part of the pool lies on one of them
	// only. btrfs writes so while a disk is missing, and a replacement does
	// not change it; Mirror does (BUG-396).
	OneCopy bool `json:"one_copy,omitempty"`
	// FolderAway: the pool is mounted, its folder with the media is not.
	FolderAway bool `json:"folder_away,omitempty"`
	// ReadOnly: a disk was missing when the pool was mounted: its files can be
	// read, nothing can be written until the disk is replaced (BUG-421).
	ReadOnly bool `json:"read_only,omitempty"`
	// Problem: why the pool is not mounted, or its check failed.
	Problem string `json:"problem,omitempty"`
	// Old: disks that were replaced and are still in the machine.
	Old []OldDisk `json:"old_disks,omitempty"`
	// Change of the disks or the protection that is under way (DIST-046).
	Change  *Changing `json:"change,omitempty"`
	Members []Member  `json:"members"`
}

// MDHealth reads the array md (md127) from sysfs (sysBlock: /sys/block).
func MDHealth(sysBlock, md string) Health {
	dir := filepath.Join(sysBlock, md, "md")
	read := func(name string) string {
		b, _ := os.ReadFile(filepath.Join(dir, name))
		return strings.TrimSpace(string(b))
	}
	h := Health{State: HealthOK, Rebuild: -1}
	if read("array_state") == "" {
		return Health{State: HealthUnknown, Rebuild: -1}
	}
	devs, _ := filepath.Glob(filepath.Join(dir, "dev-*"))
	for _, d := range devs {
		state, _ := os.ReadFile(filepath.Join(d, "state"))
		m := Member{Device: "/dev/" + strings.TrimPrefix(filepath.Base(d), "dev-"), State: MemberOK}
		s := string(state)
		switch {
		case strings.Contains(s, "faulty"):
			m.State = MemberFailed
		case strings.Contains(s, "spare") && !strings.Contains(s, "in_sync"):
			m.State = MemberRebuilding
		case !strings.Contains(s, "in_sync"):
			m.State = MemberSpare
		}
		h.Members = append(h.Members, m)
	}
	degraded, _ := strconv.Atoi(read("degraded"))
	for range degraded - countFailed(h.Members) {
		h.Members = append(h.Members, Member{State: MemberMissing})
	}
	if degraded > 0 {
		h.State = HealthDegraded
	}
	if a := read("sync_action"); a == "recover" || a == "resync" || a == "reshape" {
		if done, total, ok := fraction(read("sync_completed")); ok {
			h.Rebuild = float64(done) / float64(total)
		}
		if a == "recover" || degraded > 0 {
			h.State = HealthRebuilding
		}
	}
	if h.State != HealthRebuilding {
		// "spare" alone: the disk waits, nothing fills it.
		for i := range h.Members {
			if h.Members[i].State == MemberRebuilding {
				h.Members[i].State = MemberSpare
			}
		}
	}
	return h
}

func countFailed(ms []Member) int {
	n := 0
	for _, m := range ms {
		if m.State == MemberFailed {
			n++
		}
	}
	return n
}

// fraction parses sysfs' "123 / 456".
func fraction(s string) (uint64, uint64, bool) {
	a, b, ok := strings.Cut(s, "/")
	if !ok {
		return 0, 0, false
	}
	x, e1 := strconv.ParseUint(strings.TrimSpace(a), 10, 64)
	y, e2 := strconv.ParseUint(strings.TrimSpace(b), 10, 64)
	if e1 != nil || e2 != nil || y == 0 {
		return 0, 0, false
	}
	return x, y, true
}

var (
	totalRE   = regexp.MustCompile(`Total devices (\d+)`)
	devidRE   = regexp.MustCompile(`(?m)^\s*devid\s+(\d+)\s.*?path\s+(\S+)(.*)$`)
	statRE    = regexp.MustCompile(`(?m)^\[(\S+)\]\.(\w+_errs)\s+(\d+)`)
	percentRE = regexp.MustCompile(`([\d.]+)% done`)
	cutOffRE  = regexp.MustCompile(`\b(canceled|suspended) on `)
	layoutRE  = regexp.MustCompile(`^btrfs (\w+)/(\w+)$`)
	profileRE = regexp.MustCompile(`(?m)^(Data|System|Metadata), (\w+): total=(\S+),`)
	leftRE    = regexp.MustCompile(`(\d+)% left`)
)

// BtrfsHealth reads `btrfs filesystem show <mnt>`, `btrfs device stats
// <mnt>` and `btrfs replace status -1 <mnt>`. A device whose path is gone
// from /dev (exists) or that btrfs marks missing is missing. While a disk is
// replaced btrfs lists the new one as devid 0. Only "% done" is a running
// replacement: it also prints how far a canceled or suspended one came.
func BtrfsHealth(show, stats, replace string, exists func(string) bool) Health {
	h := Health{State: HealthOK, Rebuild: -1}
	errs := map[string]int{}
	for _, m := range statRE.FindAllStringSubmatch(stats, -1) {
		if m[2] == "generation_errs" {
			continue
		}
		n, _ := strconv.Atoi(m[3])
		errs[m[1]] += n
	}
	running := percentRE.FindStringSubmatch(replace)
	seen := 0
	for _, m := range devidRE.FindAllStringSubmatch(show, -1) {
		id, _ := strconv.Atoi(m[1])
		mem := Member{Device: m[2], Devid: id, State: MemberOK, Errors: errs[m[2]]}
		gone := strings.Contains(m[2]+m[3], "MISSING") || strings.HasPrefix(m[2], "<") || !exists(m[2])
		seen++ // btrfs counts both lines of devid 0 in "Total devices"
		if id == 0 {
			if running != nil && !gone {
				mem.State = MemberRebuilding
				h.Members = append(h.Members, mem)
			}
			continue
		}
		switch {
		case gone:
			mem.State, mem.Device = MemberMissing, ""
		case mem.Errors > 0:
			mem.State = MemberFailed
		}
		h.Members = append(h.Members, mem)
	}
	if t := totalRE.FindStringSubmatch(show); t != nil {
		total, _ := strconv.Atoi(t[1])
		for range total - seen {
			h.Members = append(h.Members, Member{State: MemberMissing})
		}
	}
	for _, m := range h.Members {
		if m.State != MemberOK {
			h.State = HealthDegraded
		}
	}
	if running != nil {
		v, _ := strconv.ParseFloat(running[1], 64)
		h.Rebuild, h.State = v/100, HealthRebuilding
	} else if h.State == HealthDegraded && cutOffRE.MatchString(replace) {
		h.Interrupted = true
	}
	return h
}

// inLayout: everything in the pool is stored the way its layout says.
// df is `btrfs filesystem df`. An empty group of another kind counts as well:
// the next files go there.
func inLayout(df, layout string) bool {
	want := layoutRE.FindStringSubmatch(layout)
	if want == nil {
		return true
	}
	for _, m := range profileRE.FindAllStringSubmatch(df, -1) {
		kind := want[2]
		if m[1] == "Data" {
			kind = want[1]
		}
		if m[3] != "0.00B" && !strings.EqualFold(m[2], kind) {
			return false
		}
	}
	return true
}

// oneCopy corrects the health of a pool whose disks are all there while part
// of it is not stored as it should be. balance is `btrfs balance status`.
func (h *Health) oneCopy(balance string) {
	if h.State != HealthOK {
		return
	}
	h.State, h.OneCopy = HealthDegraded, true
	if strings.Contains(balance, "is running") {
		h.State = HealthRebuilding
		if m := leftRE.FindStringSubmatch(balance); m != nil {
			left, _ := strconv.Atoi(m[1])
			h.Rebuild = 1 - float64(left)/100
		}
	}
}

// mdName is the kernel name (md127) behind /dev/md/<pool>, or "".
func mdName(pool string) string {
	target, err := filepath.EvalSymlinks("/dev/md/" + pool)
	if err != nil {
		return ""
	}
	return filepath.Base(target)
}

// deviceExists: the device node is there.
func deviceExists(dev string) bool {
	_, err := os.Stat(dev)
	return err == nil && Backing(dev) != "" // an opened volume outlives its disk
}

// Status of the pool (root: btrfs reads its devices through ioctls).
// exists tells whether a device node is there (nil: look in /dev).
func Status(ctx context.Context, run Runner, p Paths, pool string, exists func(string) bool) Health {
	h := status(ctx, run, p, pool, exists)
	_, _, mounted := Usage(filepath.Join(p.Pools, pool))
	_, _, media := Usage(filepath.Join(p.Media, pool))
	h.FolderAway = mounted && !media
	h.ReadOnly = mounted && ReadOnly(filepath.Join(p.Pools, pool))
	x := info(p, pool)
	switch {
	case h.ReadOnly:
		// All disks may be there again: KeepMounted opens it as soon as nobody
		// has a file open.
		if h.State == HealthOK || h.OneCopy {
			h.State, h.OneCopy = HealthDegraded, false
		}
	case !mounted && h.State == HealthOK:
		// All disks are there, and yet nobody can open a file.
		h.State = HealthDown
		if layoutRE.MatchString(x.Layout) {
			if h.Problem = look(ctx, run, p, x.UUID).Problem; h.Problem == "" {
				h.Problem = ProblemRefused
			}
		}
	case mounted && x.UUID != "":
		if data, err := os.ReadFile(p.checkMark(x.UUID)); err == nil {
			if strings.HasPrefix(string(data), "failed") {
				h.State, h.Problem = HealthDegraded, ProblemCheck
			} else if h.State == HealthOK {
				h.State = HealthChecking
			}
		}
		if ch := LoadChange(p, x); ch != nil {
			h.Change = changing(ctx, run, p, x, ch)
			if h.State == HealthOK {
				h.State = HealthChanging
			}
		}
		if h.State != HealthRebuilding && layoutRE.MatchString(x.Layout) {
			h.Old = oldDisks(ctx, run, x.UUID, h.Members)
		}
	}
	return h
}

// oldDisks finds disks that were replaced earlier and are still in the
// machine: they carry the UUID of the pool, and btrfs does not count them. The
// system never writes to them; the person is told which one can be taken out.
// The UUIDs come from udev, as this runs every few minutes: blkid would read
// every disk of the machine and never let one sleep (BUG-874).
func oldDisks(ctx context.Context, run Runner, uuid string, members []Member) []OldDisk {
	ours := map[string]bool{}
	for _, m := range members {
		ours[m.Device] = true
	}
	out, _ := run.Run(ctx, "", "lsblk", "-nP", "-o", "PATH,UUID")
	var old []OldDisk
	for line := range strings.Lines(out) {
		f := pairRE.FindAllStringSubmatch(line, -1)
		if len(f) != 2 || f[1][2] != uuid || ours[f[0][2]] {
			continue
		}
		dev := f[0][2]
		ours[dev] = true // listed once under each of its parents
		d := OldDisk{Device: dev}
		about, _ := run.Run(ctx, "", "lsblk", "-dbnP", "-o", "MODEL,SERIAL,SIZE", Backing(dev))
		for _, m := range pairRE.FindAllStringSubmatch(about, -1) {
			switch m[1] {
			case "MODEL":
				d.Model = strings.TrimSpace(m[2])
			case "SERIAL":
				d.Serial = strings.TrimSpace(m[2])
			case "SIZE":
				d.Size, _ = strconv.ParseUint(m[2], 10, 64)
			}
		}
		old = append(old, d)
	}
	return old
}

var pairRE = regexp.MustCompile(`(\w+)="([^"]*)"`)

func status(ctx context.Context, run Runner, p Paths, pool string, exists func(string) bool) Health {
	if exists == nil {
		exists = deviceExists
	}
	if md := mdName(pool); md != "" {
		return MDHealth("/sys/block", md)
	}
	mnt := filepath.Join(p.Pools, pool)
	// By UUID: a pool that lost a disk at boot is not mounted, and its
	// mount point would show the filesystem under it.
	target := mnt
	if uuid := poolUUID(p, pool); uuid != "" {
		target = uuid
	}
	_, _, mounted := Usage(mnt)
	replaceStatus := func() (string, bool) {
		if !mounted {
			return "", false
		}
		out, _ := run.Run(ctx, "", "btrfs", "replace", "status", "-1", mnt)
		return out, percentRE.MatchString(out)
	}
	_, running := replaceStatus()
	show, err := run.Run(ctx, "", "btrfs", "filesystem", "show", target)
	if err != nil {
		return Health{State: HealthUnknown, Rebuild: -1}
	}
	replace, still := replaceStatus()
	if running && !still {
		// It ended between the two answers: the list of disks is the old
		// one, and a pool that is whole would be called degraded.
		if show, err = run.Run(ctx, "", "btrfs", "filesystem", "show", target); err != nil {
			return Health{State: HealthUnknown, Rebuild: -1}
		}
	}
	var stats string
	if mounted {
		stats, _ = run.Run(ctx, "", "btrfs", "device", "stats", mnt)
	}
	h := BtrfsHealth(show, stats, replace, exists)
	if mounted {
		x := info(p, pool)
		// While its protection is being changed it is stored both ways.
		if df, err := run.Run(ctx, "", "btrfs", "filesystem", "df", mnt); err == nil && LoadChange(p, x) == nil && !inLayout(df, x.Layout) {
			// Its exit status says only whether one runs.
			balance, _ := run.Run(ctx, "", "btrfs", "balance", "status", mnt)
			h.oneCopy(balance)
		}
	}
	return h
}

// info is what the mount unit of pool tells.
func info(p Paths, pool string) Pool {
	for _, x := range List(p) {
		if x.Name == pool {
			return x
		}
	}
	return Pool{}
}

// poolUUID is the filesystem UUID of pool from its mount unit.
func poolUUID(p Paths, pool string) string { return info(p, pool).UUID }

// Replace puts the new disk in place of the failed or missing one of the
// pool: `mdadm --add` after removing what failed, or `btrfs replace` of
// the missing device. The rebuild runs on in the background; Status shows
// its progress.
func (c *Creator) Replace(ctx context.Context, pool string, disk Disk) (err error) {
	if err := ValidName(pool); err != nil {
		return err
	}
	run := func(name string, args ...string) (string, error) {
		out, err := c.Run.Run(ctx, "", name, args...)
		if err != nil {
			return out, fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
		}
		return out, nil
	}
	x := info(c.Paths, pool)
	join := func() error {
		d, err := c.newDisk(ctx, x, disk)
		disk = d
		return err
	}
	defer func() {
		if err != nil && filepath.Dir(disk.Path) == c.Paths.Mapper {
			c.forgetVolumes(context.WithoutCancel(ctx), x.Crypt, []Disk{disk}) // free again for the next try
		}
	}()
	if mdName(pool) != "" {
		if err := join(); err != nil {
			return err
		}
		md := "/dev/md/" + pool
		// Members that failed or vanished leave the array first; none is fine.
		_, _ = run("mdadm", md, "--remove", "failed")
		_, _ = run("mdadm", md, "--remove", "detached")
		_, err := run("mdadm", md, "--add", disk.Path)
		return err
	}
	h := Status(ctx, c.Run, c.Paths, pool, c.Exists)
	mnt := filepath.Join(c.Paths.Pools, pool)
	_, _, wasMounted := Usage(mnt)
	if h.Change != nil && wasMounted {
		// The dead disk comes first; the timer goes on with the change afterwards.
		c.stopChange(ctx, pool)
	}
	if !wasMounted && h.State == HealthDegraded {
		// Lost a disk before this boot: btrfs mounts it only degraded, and
		// only a mounted filesystem tells which devid is missing (BUG-358).
		uuid := poolUUID(c.Paths, pool)
		if uuid == "" {
			return errors.New("the pool's filesystem is unknown")
		}
		// By systemd, not here: this helper has mounts of its own, and what it
		// mounts itself nobody else sees, not the unit that replaces either.
		// systemd must not take it down again because a disk of it is missing.
		src := "UUID=" + uuid
		for _, m := range h.Members {
			if m.Device != "" {
				src = m.Device // the name with the UUID may be that of a disk replaced earlier
				break
			}
		}
		if _, err := run("systemd-run", "--wait", "--collect", "--quiet", "--description=Kinolune OS: mount the pool "+pool,
			"mount", "-o", "degraded,subvolid=5,compress=zstd:1,noatime,x-systemd.device-bound=no", src, mnt); err != nil {
			return err
		}
		h = Status(ctx, c.Run, c.Paths, pool, c.Exists)
	}
	if h.State == HealthRebuilding && !wasMounted {
		// A restart had cut a replacement off, and btrfs goes on with it.
		mountFolders(ctx, outside{c.Run}, c.Paths, pool)
		return nil
	}
	if h.State == HealthRebuilding {
		// Also one that btrfs took up again when the pool was mounted.
		return errors.New("a disk of this pool is being replaced already")
	}
	devid := 0
	for _, m := range h.Members {
		if m.State != MemberOK && m.Devid > 0 {
			devid = m.Devid
			break
		}
	}
	if devid == 0 {
		return errors.New("no failed or missing disk to replace in this pool")
	}
	if h.ReadOnly {
		if err := makeWritable(ctx, c.Run, c.Paths, info(c.Paths, pool)); err != nil {
			return err
		}
		defer func() {
			if err != nil {
				// The pool goes back to what it was. With a file open for writing it stays so.
				_, _ = outside{c.Run}.Run(context.WithoutCancel(ctx), "", "mount", "-o", "remount,ro", mnt)
			}
		}()
	}
	if err := join(); err != nil {
		return err
	}
	// A check of both copies stands in the way; its mark stays, it begins again.
	_, _ = run("systemctl", "stop", "kinolune-check-"+pool+".service")
	// The folders of the pool, if they went down with it. When one does not come
	// back the replacement goes on, and the state says so (FolderAway).
	mountFolders(ctx, outside{c.Run}, c.Paths, pool)
	// They may have come under the name of another disk than the pool has
	// (BUG-398).
	_, _ = run("systemd-run", "--wait", "--collect", "--quiet", "/usr/libexec/alpha/alpha-notify", "mounts")
	if err := c.startReplace(ctx, pool, devid, disk.Path, mnt); err != nil {
		return err
	}
	return nil
}

// How long startReplace waits for btrfs to say that it began, and how often
// it asks (tests shorten both).
var (
	replaceWait = 20 * time.Second
	replacePoll = 200 * time.Millisecond
)

// startReplace runs `btrfs replace` as a unit of its own and returns when it
// has begun. Not as a child: the kernel copies in the name of the process
// that asked, and drops the replacement when that process is killed. Without
// -B btrfs leaves such a process behind, in the unit of this helper, and
// systemd kills all of it when the helper has answered (BUG-396).
//
// Then the same unit mirrors what was written while the disk was missing:
// btrfs keeps it in one copy, on the old disk, also after the replacement.
// Were that disk to die next, the pool would be lost (BUG-396).
func (c *Creator) startReplace(ctx context.Context, pool string, devid int, disk, mnt string) error {
	unit := "kinolune-replace-" + pool + ".service"
	status := func() string {
		out, _ := c.Run.Run(ctx, "", "btrfs", "replace", "status", "-1", mnt)
		return out
	}
	before := status()
	x := info(c.Paths, pool)
	// Left over from a replacement that failed; systemd-run refuses its name.
	_, _ = c.Run.Run(ctx, "", "systemctl", "reset-failed", unit)
	args := append([]string{"--unit=" + unit, "--service-type=exec", "--expand-environment=no", "--description=Kinolune OS: a new disk for the pool " + pool},
		poolCommand(x, mnt, strconv.Itoa(devid), disk, "", c.Paths.checkMark(x.UUID))...)
	if out, err := c.Run.Run(ctx, "", "systemd-run", args...); err != nil {
		return fmt.Errorf("the replacement was not started: %w: %s", err, strings.TrimSpace(out))
	}
	for end := time.Now().Add(replaceWait); ; {
		now := status()
		switch {
		case percentRE.MatchString(now), now != before && strings.Contains(now, "finished on "):
			return nil
		}
		// While the unit runs, a replacement that btrfs ended is asked for again.
		if out, _ := c.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState,ExecMainStatus", unit); strings.Contains(out, "ActiveState=failed") {
			switch {
			case strings.Contains(out, "ExecMainStatus=28\n"):
				return ErrPoolFull
			case now != before && cutOffRE.MatchString(now):
				return fmt.Errorf("the replacement was cut off: %s", strings.TrimSpace(now))
			}
			return fmt.Errorf("btrfs did not start the replacement, see `journalctl -u %s`", unit)
		}
		if time.Now().After(end) {
			return errors.New("btrfs does not say that the replacement began")
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(replacePoll):
		}
	}
}

// ErrPoolFull: btrfs has no room to work in and refuses to replace the disk.
// The pool is as it was, its files can be read (BUG-420).
var ErrPoolFull = errors.New("btrfs has too little free space in the pool to replace the disk")

// poolGuard begins every script that changes a pool. It trusts nobody: when the
// pool is not mounted, its folder is a plain one on the disk of the system, and
// btrfs would take that disk for the pool (BUG-396). The script stands inside
// the pool all the time, so nobody can unmount it between the check and the
// work, and names it ".".
//
// systemd must not expand the variables in it: --expand-environment=no.
//
// Arguments: folder, UUID, data and metadata profile ("" keeps them), and for
// a replacement the devid and the new disk; for a check both empty and the mark
// that it takes away. The last one, for a replacement, is the note that the pool
// was without the disk (markAlone): with the new disk in its place it goes.
const poolGuard = `set -u
mnt=$1 uuid=$2 data=${3:-} meta=${4:-} devid=${5:-} disk=${6:-} mark=${7:-} note=${8:-}
refuse() { echo "refused, nothing was changed: $1" >&2; exit 1; }
fsid() { btrfs filesystem show "$1" 2>/dev/null | sed -n 's/.* uuid: //p'; }
[ -n "$uuid" ] || refuse "the filesystem of the pool is unknown"
cd -- "$mnt" || refuse "no folder $mnt"
mountpoint -q -- "$mnt" || refuse "$mnt is not mounted"
[ "$(stat -c %d:%i .)" = "$(stat -c %d:%i -- "$mnt")" ] || refuse "$mnt was mounted anew"
[ "$(fsid .)" = "$uuid" ] || refuse "$mnt is not the pool $uuid"
for system in / /var /sysroot; do
  [ "$(fsid "$system")" != "$uuid" ] || refuse "$uuid is the filesystem of $system"
done
# Every disk of a mirror ends 2 GiB before its end: a room in which nobody can
# write. A dead disk is replaced with it; btrfs refuses without it in a full
# pool. Measured with 8 GiB to 4 TB: 1 GiB is enough, 512 MiB is not (BUG-420).
reserve=2147483648
devices() { btrfs filesystem show --raw . | sed -n 's|^[[:space:]]*devid *\([0-9]*\) size \([0-9]*\) used \([0-9]*\) path \(/dev/[^ ]*\)$|\1 \2 \3 \4|p'; }
release() { devices | while read -r id size used dev; do btrfs filesystem resize --enqueue "$id:max" . || true; done; }
# keep takes the room (again). In a pool that is too full btrfs refuses and
# changes nothing; "now" asks it even when it will most likely say so.
keep() {
  case $data in raid1*) ;; *) return 0 ;; esac
  short=0
  free=$(($(stat -f -c '%a * %S' .)))
  while read -r id size used dev; do
    [ -n "$id" ] && whole=$(blockdev --getsize64 "$dev") || continue
    [ "$whole" -ge $((8 * reserve)) ] || continue
    want=$(((whole - reserve) / 4096 * 4096))
    [ "$size" -ne "$want" ] || continue
    if [ $((size - used)) -lt $((size - want)) ] && [ "$free" -lt $((2 * reserve)) ] && [ "${1:-}" != now ]; then short=1; continue; fi
    btrfs filesystem resize --enqueue "$id:$want" . || short=1
  done <<EOF
$(devices)
EOF
  return "$short"
}
`

// reserveScript takes the room for a replacement in a healthy mirror.
const reserveScript = poolGuard + `keep || { echo "no room"; exit 28; }`

// poolScript is the only place that starts a replacement or a balance. It runs
// in a unit of its own; its arguments are those of poolGuard.
const poolScript = poolGuard + `if [ -n "$mark" ]; then
  # Both copies are compared, and the older one is put right. The mark goes only
  # after a pass that found nothing. A replacement that goes on comes first.
  while btrfs replace status -1 . | grep -q '% done'; do sleep 10; done
  for pass in 1 2 3; do
    said=$(LC_ALL=C btrfs scrub start -B . 2>&1); code=$?
    echo "$said"
    case "$code $said" in "0 "*"no errors found"*) rm -f -- "$mark"; exit 0 ;; esac
  done
  echo failed > "$mark"
  exit 1
fi
if [ -n "$devid" ]; then
  btrfs filesystem show . | grep -Eq "^[[:space:]]*devid[[:space:]]+$devid[[:space:]]" || refuse "the pool has no disk $devid"
  # One that a restart has cut off stands in the way of the next.
  case $(btrfs replace status -1 . 2>/dev/null) in *"suspended on "*) btrfs replace cancel . ;; esac
  # btrfs reserves space while it replaces, and refuses at the very start when
  # there is none ("No space left on device"); nothing has changed then. What is
  # reserved and quite empty is given back, and it is asked again. Nothing more:
  # packing half empty reservations ("usage" above 0) stopped the filesystem of
  # a nearly full pool with an error (BUG-420).
  release
  try=1 pieces= chunk=/sys/fs/btrfs/$uuid/allocation/data/chunk_size
  until said=$(LC_ALL=C btrfs replace start -B -f "$devid" "$disk" . 2>&1); do
    echo "$said" >&2
    case $said in *"No space left on device"*) ;; *) keep now; exit 1 ;; esac
    [ "$try" -lt 3 ] || { [ -z "$pieces" ] || echo "$pieces" > "$chunk"; keep now; exit 28; }
    try=$((try + 1))
    btrfs balance start -dusage=0 -musage=0 . >/dev/null 2>&1 || true
    # When files lie before the metadata on the disk (after earlier replacements, or when the
    # pool grew), btrfs reserves the whole room for files first, a tenth of the disk at once,
    # and has none for the metadata then. So it takes small pieces; if that is not enough,
    # some of the metadata moves into the room beforehand and gets its second copy at the end.
    [ -n "$pieces" ] || pieces=$(cat "$chunk" 2>/dev/null)
    echo 268435456 > "$chunk" || true
    [ "$try" != 3 ] || btrfs balance start --force -mconvert=single,limit=1 -sconvert=single . || true
    btrfs filesystem sync . || true
    sleep 1
  done
  [ -z "$pieces" ] || echo "$pieces" > "$chunk" || true
  # What was reserved goes first, so that the metadata finds its old place free.
  btrfs balance start -dusage=0 . >/dev/null 2>&1 || true
  btrfs filesystem sync . || true
  case $(cat -- "$note" 2>/dev/null) in "alone "*) rm -f -- "$note" ;; esac
  # The pool goes by the name of another disk now (BUG-398).
  [ ! -x /usr/libexec/alpha/alpha-notify ] || /usr/libexec/alpha/alpha-notify mounts || true
fi
said=0
[ -z "$data" ] || release
[ -z "$data" ] || btrfs balance start --force "-dconvert=$data,soft" "-mconvert=$meta,soft" "-sconvert=$meta,soft" . || said=$?
keep now || true
# udev has seen the new disk while it was being filled and called it not ready.
# Whoever starts a mount of the pool later would wait for it in vain.
btrfs filesystem show . | sed -n 's|.* path \(/dev/[^ ]*\)$|\1|p' | xargs -r timeout 30 udevadm trigger --settle --action=change || true
exit "$said"`

// poolCommand is poolScript for pool x: with a devid it replaces that disk
// first. Then everything that is not stored as the layout says is brought into
// it; what is right already is left alone ("soft"). Without --force btrfs
// refuses to touch the copies of its own system area.
func poolCommand(x Pool, mnt string, replace ...string) []string {
	data, meta := "", ""
	if m := layoutRE.FindStringSubmatch(x.Layout); m != nil {
		data, meta = m[1], m[2]
	}
	return append([]string{"sh", "-c", poolScript, "kinolune-pool", mnt, x.UUID, data, meta}, replace...)
}

// ErrNoReserve: a disk of this pool could not be replaced if it died now.
var ErrNoReserve = errors.New("the pool is too full to keep room for replacing a disk")

// Reserve keeps room for a replacement in a healthy btrfs mirror (BUG-420). It
// does nothing when the room is there; pools of earlier versions get it, too.
func Reserve(ctx context.Context, run Runner, p Paths, pool string) error {
	x := info(p, pool)
	m := layoutRE.FindStringSubmatch(x.Layout)
	if m == nil || !strings.HasPrefix(m[1], "raid1") {
		return nil
	}
	out, err := run.Run(ctx, "", "sh", "-c", reserveScript, "kinolune-pool", filepath.Join(p.Pools, pool), x.UUID, m[1])
	if err != nil && strings.HasSuffix(strings.TrimSpace(out), "no room") {
		return ErrNoReserve
	}
	if err != nil {
		return fmt.Errorf("room for a replacement: %w: %s", err, strings.TrimSpace(out))
	}
	return nil
}

// Mirror finishes what a replacement leaves when it is cut off, and heals
// pools repaired before BUG-396 was fixed. In a unit of its own, like the
// replacement. A second one while the first runs is refused by systemd.
func Mirror(ctx context.Context, run Runner, p Paths, pool string) error {
	x := info(p, pool)
	if !layoutRE.MatchString(x.Layout) {
		return nil
	}
	cmd := poolCommand(x, filepath.Join(p.Pools, pool))
	unit := "kinolune-mirror-" + pool + ".service"
	_, _ = run.Run(ctx, "", "systemctl", "reset-failed", unit)
	if out, err := run.Run(ctx, "", "systemd-run", append([]string{"--unit=" + unit, "--service-type=exec", "--expand-environment=no",
		"--description=Kinolune OS: a second copy in the pool " + pool}, cmd...)...); err != nil {
		return fmt.Errorf("the second copy was not started: %w: %s", err, strings.TrimSpace(out))
	}
	return nil
}
