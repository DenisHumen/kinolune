// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Runner runs a system command without a shell (privhelper.Runner).
type Runner interface {
	Run(ctx context.Context, stdin string, name string, args ...string) (string, error)
}

// Paths where pools live; tests point them into a temporary directory.
type Paths struct {
	// Units: systemd units of the mounts (/etc/systemd/system).
	Units string
	// Pools: where each pool's top level is mounted (/var/srv/pools).
	Pools string
	// Media: the media folder; a pool's "media" subvolume is mounted in it
	// as <Media>/<name>, so the Samba share Media and the media server (its
	// library root) see it at once (/var/srv/media).
	Media string
	// MDConf: mdadm's configuration (/etc/mdadm.conf).
	MDConf string
	// Work: a place for temporary mounts (/run/alpha-storage).
	Work string
	// Checks: marks of pools whose copies have to be compared
	// (/var/lib/kinolune-pools).
	Checks string
	// ByUUID: udev's links to filesystems (/dev/disk/by-uuid); "" when there
	// is no udev to wait for (tests).
	ByUUID string
	// Crypttab names the encrypted disks of the pools (/etc/crypttab), Keys
	// has their keys (/etc/cryptsetup-keys.d), Mapper the opened ones
	// (/dev/mapper). DIST-063.
	Crypttab, Keys, Mapper string
}

// DefaultPaths are the paths on Kinolune OS.
var DefaultPaths = Paths{
	Units:  "/etc/systemd/system",
	Pools:  "/var/srv/pools",
	Media:  "/var/srv/media",
	MDConf: "/etc/mdadm.conf",
	Work:   "/run/alpha-storage",
	Checks: "/var/lib/kinolune-pools",
	ByUUID: "/dev/disk/by-uuid",

	Crypttab: "/etc/crypttab",
	Keys:     "/etc/cryptsetup-keys.d",
	Mapper:   "/dev/mapper",
}

// NotifyProgram is mdadm's PROGRAM: it turns a failed disk into a notice.
const NotifyProgram = "/usr/libexec/alpha/alpha-notify-mdadm"

// Subvolumes made in every pool.
var Subvolumes = []string{"media", "photos", "shares", "backups"}

// MediaContext is the SELinux label of what Samba and the media server
// read (file_contexts.local labels /var/srv/media the same).
const MediaContext = "system_u:object_r:samba_share_t:s0"

var nameRE = regexp.MustCompile(`^[a-z][a-z0-9]{0,15}$`)

// ValidName checks a pool name: a-z and digits, up to 16, a letter first
// (it becomes a folder, a label and a systemd unit name without escaping).
func ValidName(name string) error {
	if !nameRE.MatchString(name) {
		return errors.New("pool name: a–z and digits, up to 16, starting with a letter")
	}
	return nil
}

// Disk is a candidate disk as lsblk reports it.
type Disk struct {
	Path string
	Size uint64
	// Copies: we formatted it for backup copies (its label says so).
	Copies bool
}

// CopiesLabel of the filesystem on a disk formatted for copies (DIST-027).
const CopiesLabel = "kinolune-backup"

type lsblkDev struct {
	Name        string     `json:"name"`
	Path        string     `json:"path"`
	Type        string     `json:"type"`
	Size        uint64     `json:"size"`
	RO          bool       `json:"ro"`
	UUID        string     `json:"uuid"`
	Label       string     `json:"label"`
	MountPoints []string   `json:"mountpoints"`
	Children    []lsblkDev `json:"children"`
}

// mounted: the device or anything on it is mounted or in use (a holder,
// such as an md array or LVM, shows as a child).
func (d lsblkDev) busy() bool {
	for _, m := range d.MountPoints {
		if m != "" {
			return true
		}
	}
	for _, c := range d.Children {
		if c.busy() || c.array() || c.Type == "lvm" || c.Type == "crypt" {
			return true
		}
	}
	return false
}

// array: an md array; one that waits for its other disks has the type "md".
func (d lsblkDev) array() bool {
	return strings.HasPrefix(d.Type, "raid") || d.Type == "linear" || d.Type == "md"
}

// taken: why a filesystem on the disk may not go (uuid → words), or "".
func (d lsblkDev) taken(uuids map[string]string) string {
	if w := uuids[d.UUID]; d.UUID != "" && w != "" {
		return w
	}
	for _, c := range d.Children {
		if w := c.taken(uuids); w != "" {
			return w
		}
	}
	return ""
}

func (d lsblkDev) copies() bool {
	return d.Label == CopiesLabel || slices.ContainsFunc(d.Children, lsblkDev.copies)
}

// PoolUUIDs are the filesystem UUIDs of the pools.
func PoolUUIDs(p Paths) map[string]bool {
	out := map[string]bool{}
	for _, x := range List(p) {
		if x.UUID != "" {
			out[x.UUID] = true
		}
	}
	return out
}

// CheckDisks reads the disks at paths with lsblk and refuses any that is
// not a whole disk, is read-only, mounted, in use or taken by a pool or a
// backup (its filesystem UUID and why: the other disks of a btrfs pool show
// it unmounted). Returns their sizes.
func CheckDisks(ctx context.Context, run Runner, paths []string, taken map[string]string) ([]Disk, error) {
	if len(paths) == 0 {
		return nil, errors.New("no disks chosen")
	}
	seen := map[string]bool{}
	var out []Disk
	for _, p := range paths {
		if !strings.HasPrefix(p, "/dev/") || strings.Contains(p, "..") {
			return nil, fmt.Errorf("%q is not a device", p)
		}
		real, err := filepath.EvalSymlinks(p)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", p, err)
		}
		if seen[real] {
			return nil, fmt.Errorf("%s chosen twice", p)
		}
		seen[real] = true
		js, err := run.Run(ctx, "", "lsblk", "-J", "-b", "-o", "NAME,PATH,TYPE,SIZE,RO,UUID,LABEL,MOUNTPOINTS", real)
		if err != nil {
			return nil, fmt.Errorf("lsblk %s: %w", real, err)
		}
		var r struct {
			Devices []lsblkDev `json:"blockdevices"`
		}
		if err := json.Unmarshal([]byte(js), &r); err != nil || len(r.Devices) != 1 {
			return nil, fmt.Errorf("lsblk %s: unexpected answer", real)
		}
		d := r.Devices[0]
		switch {
		case d.Type != "disk":
			return nil, fmt.Errorf("%s is a %s, not a whole disk", p, d.Type)
		case d.RO:
			return nil, fmt.Errorf("%s is read-only", p)
		case d.busy():
			return nil, fmt.Errorf("%s is in use (mounted or part of an array)", p)
		case d.taken(taken) != "":
			return nil, fmt.Errorf("%s %s", p, d.taken(taken))
		case d.Size < MinDiskSize:
			return nil, fmt.Errorf("%s is too small", p)
		}
		out = append(out, Disk{Path: real, Size: d.Size, Copies: d.copies()})
	}
	return out, nil
}

// LetGo stops what another system left on the disk dev and the kernel started
// by itself: RAID arrays and LVM volumes. They hold the disk, so it could not
// be erased (BUG-972). An array of our own storage is refused, started or not;
// a disk with anything mounted, unlocked or taken is left as it is, and
// CheckDisks refuses it. The other disks of the array keep their data.
func LetGo(ctx context.Context, run Runner, p Paths, dev string, taken map[string]string) error {
	js, err := run.Run(ctx, "", "lsblk", "-J", "-b", "-o", "NAME,PATH,TYPE,SIZE,RO,UUID,LABEL,MOUNTPOINTS", dev)
	if err != nil {
		return fmt.Errorf("lsblk %s: %w", dev, err)
	}
	var r struct {
		Devices []lsblkDev `json:"blockdevices"`
	}
	if err := json.Unmarshal([]byte(js), &r); err != nil || len(r.Devices) != 1 {
		return fmt.Errorf("lsblk %s: unexpected answer", dev)
	}
	conf, err := os.ReadFile(p.MDConf)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	plain := strings.NewReplacer(":", "", "-", "")
	known := plain.Replace(string(conf))
	var stop [][]string // what stands on top of another one comes first
	seen, free, ours := map[string]bool{}, true, false
	var walk func(d lsblkDev)
	walk = func(d lsblkDev) {
		for _, c := range d.Children {
			walk(c)
		}
		free = free && d.Type != "crypt" && !slices.ContainsFunc(d.MountPoints, func(m string) bool { return m != "" })
		ours = ours || d.UUID != "" && strings.Contains(known, plain.Replace(d.UUID))
		if seen[d.Path] {
			return
		}
		seen[d.Path] = true
		switch {
		case d.Type == "lvm":
			stop = append(stop, []string{"dmsetup", "remove", "--retry", d.Name})
		case d.array():
			stop = append(stop, []string{"mdadm", "--stop", d.Path})
		}
	}
	walk(r.Devices[0])
	if ours {
		return fmt.Errorf("%s is part of an array of a storage", dev)
	}
	if !free || r.Devices[0].taken(taken) != "" {
		return nil
	}
	for _, c := range stop {
		if out, err := run.Run(ctx, "", c[0], c[1:]...); err != nil {
			return fmt.Errorf("%s: %w: %s", strings.Join(c, " "), err, strings.TrimSpace(out))
		}
	}
	return nil
}

// Creator builds pools.
type Creator struct {
	Run   Runner
	Paths Paths
	// Chown sets the owner of a path (tests: no-op).
	Chown func(path string, uid, gid int) error
	// Exists tells whether a device node is there (nil: look in /dev).
	Exists func(string) bool
	// Encrypt the disks of a new pool. Key is its recovery key afterwards, and
	// before BringIn what the person typed. Exposed: they know that the disk of
	// this system is open for everybody, and the key will lie on it.
	Encrypt bool
	Key     string
	Exposed bool
}

// NewFilesystem returns the UUID of the filesystem just made on devices once
// udev knows it: lsblk, the mount units and the backups find it through udev.
// udev does not watch a disk while it handles its last change, so it may miss
// mkfs right after wipefs, for good ("udevadm settle" does not help). It is
// asked to look again. No "udevadm trigger --settle" or "udevadm wait": they
// wait for messages that do not reach the private network of the helper.
func NewFilesystem(ctx context.Context, run Runner, p Paths, devices ...string) (string, error) {
	out, err := run.Run(ctx, "", "blkid", "-s", "UUID", "-o", "value", devices[0])
	uuid := strings.TrimSpace(out)
	if err != nil || uuid == "" {
		return "", errors.New("the new filesystem has no UUID")
	}
	if _, err := run.Run(ctx, "", "udevadm", append([]string{"trigger", "--action=change"}, devices...)...); err != nil {
		return "", fmt.Errorf("udevadm trigger: %w", err)
	}
	if p.ByUUID == "" {
		return uuid, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	for {
		if _, err := os.Stat(filepath.Join(p.ByUUID, uuid)); err == nil {
			return uuid, nil
		}
		select {
		case <-ctx.Done():
			return "", fmt.Errorf("the system does not see the new filesystem on %s", devices[0])
		case <-time.After(50 * time.Millisecond):
		}
	}
}

// Create wipes disks and builds the pool name with goal on them: an mdadm
// array when the layout needs one, btrfs with the plan's profiles, the
// subvolumes, and mount units that bring it up on every boot. The media
// subvolume appears in the media folder at once.
func (c *Creator) Create(ctx context.Context, name, goal string, disks []Disk) (_ Plan, err error) {
	if err := ValidName(name); err != nil {
		return Plan{}, err
	}
	sizes := make([]uint64, len(disks))
	paths := make([]string, len(disks))
	for i, d := range disks {
		sizes[i], paths[i] = d.Size, d.Path
	}
	plan, err := Compute(goal, sizes)
	if err != nil {
		return Plan{}, err
	}
	if labelPrefix+name == CopiesLabel {
		return Plan{}, fmt.Errorf("%q is the name of disks for copies", name)
	}
	poolDir := filepath.Join(c.Paths.Pools, name)
	if _, err := os.Stat(c.unitPath(poolDir)); err == nil {
		return Plan{}, fmt.Errorf("a pool named %q exists", name)
	}
	crypt := ""
	if c.Encrypt {
		if !c.Paths.CanEncrypt() {
			return Plan{}, &RefusedError{RefuseKeyExposed}
		}
		crypt, c.Key = newCryptID(), newKey()
		if err := c.Paths.writeKey(crypt, c.Key); err != nil {
			return Plan{}, err
		}
		volumes, e := c.encrypt(ctx, name, crypt, disks)
		if e != nil {
			_ = os.Remove(c.Paths.keyFile(crypt))
			return Plan{}, e
		}
		for i, v := range volumes {
			paths[i], sizes[i] = v.Path, v.Size
		}
		if plan, err = Compute(goal, sizes); err != nil {
			return Plan{}, err
		}
		defer func() {
			if _, e := os.Stat(c.unitPath(poolDir)); err != nil && e != nil {
				if plan.Layout.MDLevel != "" {
					_, _ = c.Run.Run(context.WithoutCancel(ctx), "", "mdadm", "--stop", "/dev/md/"+name)
					_ = c.forgetArray(context.WithoutCancel(ctx), name)
				}
				c.forgetVolumes(context.WithoutCancel(ctx), crypt, volumes)
				_ = os.Remove(c.Paths.keyFile(crypt))
			}
		}()
	}
	run := func(name string, args ...string) (string, error) {
		out, err := c.Run.Run(ctx, "", name, args...)
		if err != nil {
			return out, fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
		}
		return out, nil
	}

	for _, p := range paths {
		if _, err := run("wipefs", "-a", p); err != nil {
			return Plan{}, err
		}
	}
	devices := paths
	if lvl := plan.Layout.MDLevel; lvl != "" {
		md := "/dev/md/" + name
		args := []string{"--create", md, "--run", "--metadata=1.2",
			"--name=" + name, "--level=" + strings.TrimPrefix(lvl, "raid"),
			"--raid-devices=" + strconv.Itoa(len(paths))}
		if _, err := run("mdadm", append(args, paths...)...); err != nil {
			return Plan{}, err
		}
		if err := c.noteArray(ctx, md); err != nil {
			return Plan{}, err
		}
		devices = []string{md}
	}
	label := "kinolune-" + name
	mkfs := []string{"-f", "-K", "-L", label, "-d", plan.Layout.Data, "-m", plan.Layout.Metadata}
	if _, err := run("mkfs.btrfs", append(mkfs, devices...)...); err != nil {
		return Plan{}, err
	}
	uuid, err := NewFilesystem(ctx, c.Run, c.Paths, devices...)
	if err != nil {
		return Plan{}, err
	}
	c.waitForUUID(ctx, uuid, devices)

	if err := c.furnish(ctx, devices[0], name); err != nil {
		return Plan{}, err
	}
	return plan, c.bringIn(ctx, Pool{Name: name, UUID: uuid, Layout: plan.Layout.Describe(), Crypt: crypt})
}

// noteArray writes the array md into mdadm.conf: it gets its name at every
// boot, and mdadm --monitor watches it and tells about a failed disk through
// NotifyProgram (DIST-016).
func (c *Creator) noteArray(ctx context.Context, md string) error {
	line, err := c.Run.Run(ctx, "", "mdadm", "--detail", "--brief", md)
	if err != nil {
		return fmt.Errorf("mdadm --detail --brief %s: %w", md, err)
	}
	if err := appendLine(c.Paths.MDConf, "PROGRAM "+NotifyProgram); err != nil {
		return err
	}
	return appendLine(c.Paths.MDConf, arrayLine(line))
}

// bringIn writes the mount units of a pool that is ready on its disks and
// starts them.
func (c *Creator) bringIn(ctx context.Context, x Pool) error {
	run := func(name string, args ...string) error {
		if _, err := c.Run.Run(ctx, "", name, args...); err != nil {
			return fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
		}
		return nil
	}
	name, what := x.Name, "/dev/disk/by-uuid/"+x.UUID
	poolDir, mediaDir := filepath.Join(c.Paths.Pools, name), filepath.Join(c.Paths.Media, name)
	// The mount points are made here: systemd may not create a folder in
	// the media folder (SELinux: samba_share_t), and the mount would fail.
	for _, dir := range []string{poolDir, mediaDir} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	// nosuid, nodev: a pool of another computer brings its own files.
	pool := mountUnit(fmt.Sprintf("Kinolune pool %s (%s)", name, x.Layout),
		what, poolDir, "subvolid=5,compress=zstd:1,noatime,nosuid,nodev,"+notBound, "")
	if x.Title != "" {
		pool = strings.Replace(pool, "[Unit]\n", "[Unit]\n"+titleKey+x.Title+"\n", 1)
	}
	if x.Crypt != "" {
		pool = strings.Replace(pool, "[Unit]\n", "[Unit]\n"+cryptKey+x.Crypt+"\n", 1)
	}
	if x.System {
		how := "open"
		if x.Encrypted {
			how = "encrypted"
		}
		pool = strings.Replace(pool, "[Unit]\n", "[Unit]\n"+systemKey+how+"\n", 1)
	}
	units := map[string]string{
		c.unitPath(poolDir): pool,
		c.unitPath(mediaDir): mountUnit(fmt.Sprintf("Kinolune pool %s: media", name),
			what, mediaDir, "subvol=media,compress=zstd:1,noatime,nosuid,nodev,"+notBound, c.unitName(poolDir)),
	}
	for path, text := range units {
		if err := writeFile(path, text); err != nil {
			return err
		}
	}
	if err := run("systemctl", "daemon-reload"); err != nil {
		return err
	}
	if err := run("systemctl", "enable", "--now", c.unitName(poolDir), c.unitName(mediaDir)); err != nil {
		return err
	}
	// A pool that is not mounted is no reason to undo it: the timer comes back.
	_ = run("systemd-run", "--wait", "--collect", "--quiet", "/usr/libexec/alpha/alpha-notify", "mounts")
	if strings.HasPrefix(x.Layout, "mdadm") {
		// It reads /etc/mdadm.conf at start: the new array, the program.
		if err := run("systemctl", "enable", "mdmonitor.service"); err != nil {
			return err
		}
		return run("systemctl", "restart", "mdmonitor.service")
	}
	return nil
}

// WaitForDisk waits for the filesystem uuid of this computer, which may come
// a moment after the start, and tells whether it is there.
func WaitForDisk(ctx context.Context, run Runner, p Paths, uuid string) error {
	link := filepath.Join(p.ByUUID, uuid)
	c := &Creator{Run: run, Paths: p, Exists: func(string) bool { _, err := os.Stat(link); return err == nil }}
	c.waitForUUID(ctx, uuid, []string{"--subsystem-match=block"})
	_, err := os.Stat(link)
	return err
}

// uuidWait is how long the link of a new filesystem may take (tests: 0).
var uuidWait = 30 * time.Second

// waitForUUID waits for the by-uuid link of a new filesystem on devices and
// asks udev to look at them again meanwhile: settle only waits for events
// that are there already, and without the link the mount waits 45 s and fails
// (BUG-362). Not `udevadm trigger --settle` or `udevadm wait`: udev answers
// them over netlink, which the helper's PrivateNetwork cuts off. If the link
// never comes, the mount says so.
func (c *Creator) waitForUUID(ctx context.Context, uuid string, devices []string) {
	exists := c.Exists
	if exists == nil {
		exists = deviceExists
	}
	link := "/dev/disk/by-uuid/" + uuid
	for end := time.Now().Add(uuidWait); !exists(link); {
		_, _ = c.Run.Run(ctx, "", "udevadm", append([]string{"trigger", "--action=change"}, devices...)...)
		_, _ = c.Run.Run(ctx, "", "udevadm", "settle", "--timeout=10")
		if exists(link) || !time.Now().Before(end) || ctx.Err() != nil {
			return
		}
		time.Sleep(time.Second)
	}
}

// unitName is the systemd mount unit of path (names here need no escaping:
// ValidName and fixed directories).
func (c *Creator) unitName(path string) string {
	return strings.ReplaceAll(strings.Trim(path, "/"), "/", "-") + ".mount"
}

func (c *Creator) unitPath(path string) string {
	return filepath.Join(c.Paths.Units, c.unitName(path))
}

// notBound: a pool of several disks stays mounted when one of them goes
// (systemd would stop the mount with the device its by-uuid link pointed
// to, DIST-017).
const notBound = "x-systemd.device-bound=false"

// mountUnit: wanted by multi-user.target, not local-fs.target, so a data
// disk that fails to come up never stops the OS from booting (05 §3.3).
func mountUnit(desc, what, where, options, after string) string {
	var b strings.Builder
	b.WriteString("# Made by the Kinolune admin (DIST-015). Remove the pool there.\n[Unit]\n")
	fmt.Fprintf(&b, "Description=%s\n", desc)
	if after != "" {
		fmt.Fprintf(&b, "Requires=%s\nAfter=%s\n", after, after)
	}
	b.WriteString("\n[Mount]\n")
	fmt.Fprintf(&b, "What=%s\nWhere=%s\nType=btrfs\nOptions=%s\nTimeoutSec=90\n", what, where, options)
	b.WriteString("\n[Install]\nWantedBy=multi-user.target\n")
	return b.String()
}

func writeFile(path, text string) error {
	return writeSynced(path, []byte(text))
}

// arrayLine is the ARRAY line of `mdadm --detail --brief` without spares=N:
// during the first sync of a RAID 5 its last disk counts as a spare, and the
// monitor would miss that spare on every later boot (BUG-360).
func arrayLine(brief string) string {
	words := strings.Fields(brief)
	words = slices.DeleteFunc(words, func(w string) bool { return strings.HasPrefix(w, "spares=") })
	return strings.Join(words, " ")
}

func appendLine(path, line string) error {
	old, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	lines := strings.Split(strings.TrimRight(string(old), "\n"), "\n")
	if slices.Contains(lines, line) {
		return nil
	}
	text := strings.TrimLeft(strings.TrimRight(string(old), "\n")+"\n"+line+"\n", "\n")
	return writeFile(path, text)
}

// Pool is an existing pool.
type Pool struct {
	Name string `json:"name"`
	// Title is what people call it; "": the name.
	Title  string `json:"title,omitempty"`
	Layout string `json:"layout"`
	// UUID of its filesystem.
	UUID string `json:"uuid,omitempty"`
	// Encrypted: its disks are; Crypt is the id of its key.
	Encrypted bool   `json:"encrypted"`
	Crypt     string `json:"-"`
	// System: a part of the disk of the system (DIST-077).
	System bool `json:"system,omitempty"`
	// Mounted: its top level is mounted now.
	Mounted bool `json:"mounted"`
	// Size and Free of the filesystem, bytes (0 when not mounted).
	Size uint64 `json:"size"`
	Free uint64 `json:"free"`
}

// List reads the pools from their mount units.
func List(p Paths) []Pool {
	matches, _ := filepath.Glob(filepath.Join(p.Units, strings.ReplaceAll(strings.Trim(p.Pools, "/"), "/", "-")+"-*.mount"))
	var out []Pool
	for _, m := range matches {
		data, err := os.ReadFile(m)
		if err != nil {
			continue
		}
		var where, desc, uuid, title, crypt, system string
		for _, l := range strings.Split(string(data), "\n") {
			if v, ok := strings.CutPrefix(l, "Where="); ok {
				where = v
			}
			if v, ok := strings.CutPrefix(l, "Description="); ok {
				desc = v
			}
			if v, ok := strings.CutPrefix(l, titleKey); ok {
				title = v
			}
			if v, ok := strings.CutPrefix(l, cryptKey); ok && cryptIDRE.MatchString(v) {
				crypt = v
			}
			if v, ok := strings.CutPrefix(l, systemKey); ok {
				system = v
			}
			if v, ok := strings.CutPrefix(l, "What=/dev/disk/by-uuid/"); ok {
				uuid = v
			}
		}
		pool := Pool{Name: filepath.Base(where), Title: title, UUID: uuid, Crypt: crypt, System: system != "", Encrypted: crypt != "" || system == "encrypted"}
		if _, layout, ok := strings.Cut(desc, "("); ok {
			pool.Layout = strings.TrimSuffix(layout, ")")
		}
		pool.Size, pool.Free, pool.Mounted = Usage(where)
		out = append(out, pool)
	}
	return out
}
