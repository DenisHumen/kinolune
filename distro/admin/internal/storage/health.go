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

// Health states of a pool.
const (
	HealthOK         = "ok"
	HealthDegraded   = "degraded"
	HealthRebuilding = "rebuilding"
	HealthUnknown    = "unknown"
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
	Interrupted bool     `json:"interrupted,omitempty"`
	Members     []Member `json:"members"`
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
		seen++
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
	return err == nil
}

// Status of the pool (root: btrfs reads its devices through ioctls).
// exists tells whether a device node is there (nil: look in /dev).
func Status(ctx context.Context, run Runner, p Paths, pool string, exists func(string) bool) Health {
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
	show, err := run.Run(ctx, "", "btrfs", "filesystem", "show", target)
	if err != nil {
		return Health{State: HealthUnknown, Rebuild: -1}
	}
	var stats, replace string
	if _, _, mounted := Usage(mnt); mounted {
		stats, _ = run.Run(ctx, "", "btrfs", "device", "stats", mnt)
		replace, _ = run.Run(ctx, "", "btrfs", "replace", "status", "-1", mnt)
	}
	return BtrfsHealth(show, stats, replace, exists)
}

// poolUUID is the filesystem UUID of pool from its mount unit.
func poolUUID(p Paths, pool string) string {
	for _, x := range List(p) {
		if x.Name == pool {
			return x.UUID
		}
	}
	return ""
}

// Replace puts the new disk in place of the failed or missing one of the
// pool: `mdadm --add` after removing what failed, or `btrfs replace` of
// the missing device. The rebuild runs on in the background; Status shows
// its progress.
func (c *Creator) Replace(ctx context.Context, pool string, disk Disk) error {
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
	if mdName(pool) != "" {
		if _, err := run("wipefs", "-a", disk.Path); err != nil {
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
	if _, _, mounted := Usage(mnt); !mounted && h.State == HealthDegraded {
		// Lost a disk before this boot: btrfs mounts it only degraded, and
		// only a mounted filesystem tells which devid is missing (BUG-358).
		uuid := poolUUID(c.Paths, pool)
		if uuid == "" {
			return errors.New("the pool's filesystem is unknown")
		}
		if _, err := run("mount", "-o", "degraded,subvolid=5,compress=zstd:1,noatime", "UUID="+uuid, mnt); err != nil {
			return err
		}
		h = Status(ctx, c.Run, c.Paths, pool, c.Exists)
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
	if _, err := run("wipefs", "-a", disk.Path); err != nil {
		return err
	}
	if err := c.startReplace(ctx, pool, devid, disk.Path, mnt); err != nil {
		return err
	}
	// The media subvolume too, if it went down with the pool.
	media := c.unitName(filepath.Join(c.Paths.Media, pool))
	_, _ = run("systemctl", "start", media)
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
func (c *Creator) startReplace(ctx context.Context, pool string, devid int, disk, mnt string) error {
	unit := "kinolune-replace-" + pool + ".service"
	status := func() string {
		out, _ := c.Run.Run(ctx, "", "btrfs", "replace", "status", "-1", mnt)
		return out
	}
	before := status()
	// Left over from a replacement that failed; systemd-run refuses its name.
	_, _ = c.Run.Run(ctx, "", "systemctl", "reset-failed", unit)
	args := []string{"--unit=" + unit, "--service-type=exec", "--description=Kinolune OS: a new disk for the pool " + pool,
		"btrfs", "replace", "start", "-B", "-f", strconv.Itoa(devid), disk, mnt}
	if out, err := c.Run.Run(ctx, "", "systemd-run", args...); err != nil {
		return fmt.Errorf("the replacement was not started: %w: %s", err, strings.TrimSpace(out))
	}
	for end := time.Now().Add(replaceWait); ; {
		now := status()
		switch {
		case percentRE.MatchString(now), now != before && strings.Contains(now, "finished on "):
			return nil
		case now != before && cutOffRE.MatchString(now):
			return fmt.Errorf("the replacement was cut off: %s", strings.TrimSpace(now))
		}
		if out, _ := c.Run.Run(ctx, "", "systemctl", "show", "--property=ActiveState", "--value", unit); strings.TrimSpace(out) == "failed" {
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
