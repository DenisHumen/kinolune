// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

// The name a person gives a pool, taking it off this computer, bringing it in
// from another one, and erasing it (DIST-046).

// titleKey holds the title in the mount unit; systemd ignores keys with X-.
const titleKey = "X-KinoluneTitle="

var titleLineRE = regexp.MustCompile(`(?m)^` + titleKey + `.*\n`)

// ErrTitle: such a title is not possible.
var ErrTitle = errors.New("a title has letters, digits, spaces, '-', '_' and '.', 40 at most")

// ValidTitle checks what a person calls a pool. "" is the name itself.
func ValidTitle(s string) error {
	if !utf8.ValidString(s) || utf8.RuneCountInString(s) > 40 || strings.TrimSpace(s) != s {
		return ErrTitle
	}
	for _, r := range s {
		if !unicode.IsLetter(r) && !unicode.IsMark(r) && !unicode.IsDigit(r) && !strings.ContainsRune(" -_.", r) {
			return ErrTitle
		}
	}
	return nil
}

// Label is what people call the pool.
func (x Pool) Label() string {
	if x.Title != "" {
		return x.Title
	}
	return x.Name
}

// SetTitle renames a pool for people. Its folders keep their place: programs,
// televisions and copies go on finding them.
func (c *Creator) SetTitle(ctx context.Context, pool, title string) error {
	if err := ValidTitle(title); err != nil {
		return err
	}
	x := info(c.Paths, pool)
	if x.Name == "" {
		return fmt.Errorf("no pool %q", pool)
	}
	return c.editUnit(ctx, x, func(text string) string {
		text = titleLineRE.ReplaceAllString(text, "")
		if title == "" {
			return text
		}
		return strings.Replace(text, "[Unit]\n", "[Unit]\n"+titleKey+title+"\n", 1)
	})
}

// Card lies in the top folder of a pool that is taken off a computer and tells
// the next one what it cannot see on the disks.
type Card struct {
	Name  string `json:"name"`
	Title string `json:"title,omitempty"`
	// Machine it came from, as a hash of machine-id.
	Machine string `json:"machine,omitempty"`
	// Folders and Copies belong to the helper: the shared folders, and the
	// copies that included this pool.
	Folders json.RawMessage     `json:"folders,omitempty"`
	Copies  map[string][]string `json:"copies,omitempty"`
}

const cardFile = "kinolune-pool.json"

// WriteCard into the mounted pool.
func WriteCard(p Paths, pool string, card Card) error {
	data, err := json.MarshalIndent(card, "", "  ")
	if err != nil {
		return err
	}
	return writeSynced(filepath.Join(p.Pools, pool, cardFile), data)
}

// readCard trusts nothing: the disk may come from anywhere.
func readCard(root *os.Root) Card {
	var card Card
	fi, err := root.Lstat(cardFile)
	if err != nil || !fi.Mode().IsRegular() || fi.Size() > 1<<20 {
		return card
	}
	f, err := root.Open(cardFile)
	if err != nil {
		return card
	}
	defer f.Close()
	data, _ := io.ReadAll(io.LimitReader(f, 1<<20))
	if json.Unmarshal(data, &card) != nil || ValidTitle(card.Title) != nil {
		return Card{}
	}
	return card
}

// --- taking a pool off -----------------------------------------------------------------

// ErrInUse: a program has files of the pool open.
var ErrInUse = errors.New("the pool is in use")

func (c *Creator) mountUnits(pool string) (units, dirs []string) {
	media := filepath.Join(c.Paths.Media, pool)
	dirs = []string{filepath.Join(media, ".snapshots"), media, filepath.Join(c.Paths.Pools, pool)}
	for _, d := range dirs {
		units = append(units, c.unitName(d))
	}
	return units, dirs
}

// members are all disks that carry the pool, the ones replaced earlier too.
func (c *Creator) members(ctx context.Context, x Pool) []string {
	var out []string
	if md := mdName(x.Name); md != "" {
		devs, _ := filepath.Glob(filepath.Join("/sys/block", md, "md/dev-*"))
		for _, d := range devs {
			out = append(out, "/dev/"+strings.TrimPrefix(filepath.Base(d), "dev-"))
		}
		return out
	}
	if x.UUID == "" {
		return nil
	}
	list, _ := c.Run.Run(ctx, "", "blkid", "-c", "/dev/null", "-t", "UUID="+x.UUID, "-o", "device")
	return strings.Fields(list)
}

// TakeOff unmounts a pool and forgets it. Its files stay on the disks. When
// somebody has a file open nothing is changed (ErrInUse). erase makes the
// disks empty afterwards.
func (c *Creator) TakeOff(ctx context.Context, pool string, erase bool) error {
	x := info(c.Paths, pool)
	if x.Name == "" {
		return fmt.Errorf("no pool %q", pool)
	}
	if x.System {
		return &RefusedError{RefuseSystem}
	}
	disks, md := c.members(ctx, x), mdName(pool)
	var volumes []Disk
	var under []string
	for _, v := range c.Paths.volumes(x.Crypt) {
		at := filepath.Join(c.Paths.Mapper, v.Name)
		volumes = append(volumes, Disk{Path: at})
		if d := Backing(at); d != "" {
			under = append(under, d)
		}
	}
	for _, u := range []string{"kinolune-check-", "kinolune-change-", "kinolune-mirror-", "kinolune-replace-"} {
		if u == "kinolune-change-" {
			if _, _, mounted := Usage(filepath.Join(c.Paths.Pools, pool)); mounted {
				c.stopChange(ctx, pool)
			}
		}
		_, _ = c.Run.Run(ctx, "", "systemctl", "stop", u+pool+".service")
	}
	// It mounts what is not mounted and could be in the middle of it.
	_, _ = c.Run.Run(ctx, "", "systemctl", "stop", "kinolune-pool-mounts.service")
	units, dirs := c.mountUnits(pool)
	back := func() {
		ctx := context.WithoutCancel(ctx)
		for i := range slices.Backward(units) {
			_, _ = c.Run.Run(ctx, "", "systemctl", "start", units[i])
		}
	}
	for i, u := range units {
		_, _ = c.Run.Run(ctx, "", "systemctl", "stop", u)
		// systemd and alpha-notify may have mounted it one over the other.
		for range 8 {
			if _, _, mounted := Usage(dirs[i]); !mounted {
				break
			}
			if _, err := (outside{c.Run}).Run(ctx, "", "umount", dirs[i]); err != nil {
				back()
				return fmt.Errorf("%w: %s", ErrInUse, dirs[i])
			}
		}
	}
	_, _ = c.Run.Run(ctx, "", "systemctl", append([]string{"disable"}, units...)...)
	for _, u := range units {
		if err := os.Remove(filepath.Join(c.Paths.Units, u)); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	if _, err := c.Run.Run(ctx, "", "systemctl", "daemon-reload"); err != nil {
		return err
	}
	for _, dir := range dirs[1:] {
		// KeepMounted has closed them against writing.
		_, _ = c.Run.Run(ctx, "", "chattr", "-i", dir)
		_ = os.Remove(dir) // not what is in it: that would be nobody's file
	}
	if x.UUID != "" {
		_ = os.Remove(c.Paths.checkMark(x.UUID))
		_ = os.Remove(c.Paths.changeFile(x.UUID))
	}
	if md != "" {
		if out, err := c.Run.Run(ctx, "", "mdadm", "--stop", "/dev/md/"+pool); err != nil {
			return fmt.Errorf("mdadm --stop: %w: %s", err, strings.TrimSpace(out))
		}
	}
	if err := c.forgetArray(ctx, pool); err != nil {
		return err
	}
	if !erase {
		if md == "" && len(disks) > 0 {
			_, _ = c.Run.Run(ctx, "", "btrfs", append([]string{"device", "scan", "--forget"}, disks...)...)
		}
		// The key stays: on this computer the pool comes back without asking.
		c.forgetVolumes(ctx, x.Crypt, volumes)
		return nil
	}
	var errs []error
	if x.Crypt != "" {
		c.forgetVolumes(ctx, x.Crypt, volumes)
		for _, d := range under {
			// Without its key slots nobody reads the disk, with any key.
			_, err := c.cryptsetup(ctx, "luksErase", "--batch-mode", d)
			errs = append(errs, err)
		}
		_ = os.Remove(c.Paths.keyFile(x.Crypt))
		disks = under
	}
	for _, d := range disks {
		if out, err := c.Run.Run(ctx, "", "wipefs", "-a", d); err != nil {
			errs = append(errs, fmt.Errorf("wipefs %s: %w: %s", d, err, strings.TrimSpace(out)))
		}
	}
	if len(disks) > 0 {
		_, _ = c.Run.Run(ctx, "", "udevadm", append([]string{"trigger", "--action=change"}, disks...)...)
	}
	return errors.Join(errs...)
}

// forgetArray takes the array of a pool out of mdadm.conf.
func (c *Creator) forgetArray(ctx context.Context, pool string) error {
	data, err := os.ReadFile(c.Paths.MDConf)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var out []string
	gone, left := false, false
	for _, l := range strings.Split(string(data), "\n") {
		f := strings.Fields(l)
		if len(f) > 1 && f[0] == "ARRAY" {
			if f[1] == "/dev/md/"+pool {
				gone = true
				continue
			}
			left = true
		}
		out = append(out, l)
	}
	if !gone {
		return nil
	}
	if err := writeFile(c.Paths.MDConf, strings.Join(out, "\n")); err != nil {
		return err
	}
	if left {
		_, _ = c.Run.Run(ctx, "", "systemctl", "restart", "mdmonitor.service")
	} else { // without an array it ends with an error at every start
		_, _ = c.Run.Run(ctx, "", "systemctl", "disable", "--now", "mdmonitor.service")
	}
	return nil
}

// --- bringing a pool in ------------------------------------------------------------------

// Found is a pool on the disks of this computer that it does not use.
type Found struct {
	// UUID of the filesystem, or of an array that is not running.
	UUID string `json:"uuid"`
	Name string `json:"name"`
	// Array: under the files is RAID 5 or 6.
	Array bool      `json:"array,omitempty"`
	Disks []OldDisk `json:"disks"`
	// Problem: why it cannot be connected (disk_missing, …), or "".
	Problem string `json:"problem,omitempty"`
	// Encrypted; Locked: nobody knows yet what is on the disks (UUID is the id
	// of the pool's key then); NeedsKey: this computer does not have it.
	Encrypted bool `json:"encrypted,omitempty"`
	Locked    bool `json:"locked,omitempty"`
	NeedsKey  bool `json:"needs_key,omitempty"`

	device string   // the array, if it runs
	crypt  string   // id of the key
	parts  []string // the disks as they are used: the opened volumes
}

type scanned struct {
	Path        string    `json:"path"`
	Type        string    `json:"type"`
	Size        uint64    `json:"size"`
	FSType      string    `json:"fstype"`
	UUID        string    `json:"uuid"`
	Label       string    `json:"label"`
	Model       string    `json:"model"`
	Serial      string    `json:"serial"`
	MountPoints []string  `json:"mountpoints"`
	Children    []scanned `json:"children"`

	under *scanned // the disk of an opened volume
	crypt string
}

const labelPrefix = "kinolune-"

// FindPools looks for pools of Kinolune OS that no mount unit knows: taken off
// here, or from another computer.
func FindPools(ctx context.Context, run Runner, p Paths) ([]Found, error) {
	// Without NAME lsblk makes no tree: an array would not be inside its disks.
	js, err := run.Run(ctx, "", "lsblk", "-J", "-b", "-o", "NAME,PATH,TYPE,SIZE,FSTYPE,UUID,LABEL,MODEL,SERIAL,MOUNTPOINTS")
	if err != nil {
		return nil, fmt.Errorf("lsblk: %w", err)
	}
	var r struct {
		Devices []scanned `json:"blockdevices"`
	}
	if err := json.Unmarshal([]byte(js), &r); err != nil {
		return nil, fmt.Errorf("lsblk: %w", err)
	}
	known := PoolUUIDs(p)
	by := map[string]*Found{}
	var order []string
	add := func(id, name string, array bool, d scanned) *Found {
		if by[id] == nil {
			by[id] = &Found{UUID: id, Name: name, Array: array}
			order = append(order, id)
		}
		by[id].parts = append(by[id].parts, d.Path)
		if d.under != nil {
			d.Path, d.Model, d.Serial, d.Size = d.under.Path, d.under.Model, d.under.Serial, d.under.Size
			by[id].Encrypted, by[id].crypt = true, d.crypt
		}
		by[id].Disks = append(by[id].Disks, OldDisk{Device: d.Path, Model: strings.TrimSpace(d.Model), Serial: d.Serial, Size: d.Size})
		return by[id]
	}
	ours := func(d scanned) (string, bool) {
		name, ok := strings.CutPrefix(d.Label, labelPrefix)
		used := slices.ContainsFunc(d.MountPoints, func(m string) bool { return m != "" })
		return name, ok && d.FSType == "btrfs" && d.UUID != "" && !known[d.UUID] && d.Label != CopiesLabel && ValidName(name) == nil && !used
	}
	for _, d := range r.Devices {
		if d.Type != "disk" {
			continue
		}
		if m := cryptLabelRE.FindStringSubmatch(d.Label); m != nil && d.FSType == "crypto_LUKS" {
			if len(d.Children) == 0 {
				if !slices.ContainsFunc(List(p), func(x Pool) bool { return x.Crypt == m[2] }) {
					disk := d
					d.under, d.crypt = &disk, m[2]
					f := add(m[2], m[1], false, d)
					_, err := os.Stat(p.keyFile(m[2]))
					f.Locked, f.NeedsKey = true, err != nil
				}
				continue
			}
			disk := d
			d = d.Children[0]
			d.under, d.crypt = &disk, m[2]
		}
		if name, ok := ours(d); ok {
			add(d.UUID, name, false, d)
			continue
		}
		if d.FSType != "linux_raid_member" || d.UUID == "" {
			continue
		}
		if len(d.Children) == 0 {
			_, name, _ := strings.Cut(d.Label, ":") // "host:pool"
			if ValidName(name) == nil && !arrayKnown(p, name) {
				add(d.UUID, name, true, d)
			}
			continue
		}
		if name, ok := ours(d.Children[0]); ok {
			add(d.Children[0].UUID, name, true, d).device = d.Children[0].Path
		}
	}
	out := []Found{}
	for _, id := range order {
		f := by[id]
		if !f.Array && !f.Locked {
			f.Problem = look(ctx, run, p, f.UUID).Problem
		}
		out = append(out, *f)
	}
	return out, nil
}

// arrayKnown: mdadm.conf has the array of a pool of this computer that has not
// started; it is broken, not lost.
func arrayKnown(p Paths, name string) bool {
	return info(p, name).Name != "" && strings.HasPrefix(info(p, name).Layout, "mdadm")
}

var mdLevelRE = regexp.MustCompile(`^raid[56]$`)

// BringIn connects a pool that FindPools has found, under name.
func (c *Creator) BringIn(ctx context.Context, uuid, name string) (x Pool, card Card, err error) {
	if err := ValidName(name); err != nil {
		return x, card, err
	}
	if info(c.Paths, name).Name != "" {
		return x, card, fmt.Errorf("a pool named %q exists", name)
	}
	list, err := FindPools(ctx, c.Run, c.Paths)
	if err != nil {
		return x, card, err
	}
	i := slices.IndexFunc(list, func(f Found) bool { return f.UUID == uuid })
	if i < 0 {
		return x, card, fmt.Errorf("no pool with the UUID %q on the disks", uuid)
	}
	f := list[i]
	if f.Locked {
		opened, err := c.unlock(ctx, f)
		if err != nil {
			return x, card, err
		}
		id := f.crypt
		defer func() {
			if info(c.Paths, name).Name == "" {
				c.forgetVolumes(context.WithoutCancel(ctx), id, opened)
			}
		}()
		if list, err = FindPools(ctx, c.Run, c.Paths); err != nil {
			return x, card, err
		}
		i := slices.IndexFunc(list, func(f Found) bool { return f.crypt == id && !f.Locked })
		if i < 0 {
			return x, card, &RefusedError{ProblemRefused}
		}
		f = list[i]
	}
	if f.Problem != "" {
		return x, card, &RefusedError{f.Problem}
	}
	src, level := f.parts[0], ""
	if f.Array {
		if src, level, err = c.startArray(ctx, f, name); err != nil {
			return x, card, err
		}
	} else {
		_, _ = c.Run.Run(ctx, "", "btrfs", append([]string{"device", "scan"}, f.parts...)...)
	}
	x, card, err = c.inspect(ctx, src, name, level)
	x.Crypt = f.crypt
	if err == nil {
		c.waitForUUID(ctx, x.UUID, []string{src})
		err = c.bringIn(ctx, x)
	}
	if err != nil && f.Array {
		_, _ = c.Run.Run(ctx, "", "mdadm", "--stop", "/dev/md/"+name)
		_ = c.forgetArray(ctx, name)
	}
	return x, card, err
}

// startArray gives the array of a found pool the name /dev/md/<name>.
func (c *Creator) startArray(ctx context.Context, f Found, name string) (md, level string, err error) {
	run := func(args ...string) error {
		if out, err := c.Run.Run(ctx, "", "mdadm", args...); err != nil {
			return fmt.Errorf("mdadm %s: %w: %s", args[0], err, strings.TrimSpace(out))
		}
		return nil
	}
	if f.device != "" {
		if err := run("--stop", f.device); err != nil {
			return "", "", err
		}
	}
	md = "/dev/md/" + name
	args := []string{"--assemble", md, "--no-degraded", "--update=name", "--name=" + name}
	args = append(args, f.parts...)
	if run(args...) != nil {
		return "", "", &RefusedError{ProblemMissing}
	}
	b, _ := os.ReadFile(filepath.Join("/sys/block", mdName(name), "md/level"))
	if level = strings.TrimSpace(string(b)); !mdLevelRE.MatchString(level) {
		_ = run("--stop", md)
		return "", "", fmt.Errorf("the array is %q, not one of Kinolune OS", level)
	}
	return md, level, c.noteArray(ctx, md)
}

// inspect opens a pool aside and reads what it is.
func (c *Creator) inspect(ctx context.Context, src, name, level string) (x Pool, card Card, err error) {
	tmp := filepath.Join(c.Paths.Work, name)
	if err := os.MkdirAll(tmp, 0o700); err != nil {
		return x, card, err
	}
	run := func(cmd string, args ...string) (string, error) {
		out, err := c.Run.Run(ctx, "", cmd, args...)
		if err != nil {
			err = fmt.Errorf("%s %s: %w", cmd, strings.Join(args, " "), err)
		}
		return out, err
	}
	if _, err := run("mount", "-o", "subvolid=5,nosuid,nodev,noexec", src, tmp); err != nil {
		return x, card, err
	}
	defer func() {
		if _, e := run("umount", tmp); err == nil {
			err = e
		}
		_ = os.Remove(tmp)
	}()
	root, err := os.OpenRoot(tmp)
	if err != nil {
		return x, card, err
	}
	defer root.Close()
	for _, sv := range []string{"media", "photos"} {
		if fi, err := root.Lstat(sv); err != nil || !fi.IsDir() {
			return x, card, fmt.Errorf("this is not a pool of Kinolune OS: no folder %s", sv)
		}
	}
	card = readCard(root)
	df, err := run("btrfs", "filesystem", "df", "--raw", tmp)
	if err != nil {
		return x, card, err
	}
	layout := layoutOf(df)
	if level != "" {
		layout = "mdadm " + level + ", " + layout
	}
	if GoalOf(layout) == "" {
		return x, card, fmt.Errorf("the pool is stored as %q, which Kinolune OS does not make", layout)
	}
	out, err := run("blkid", "-s", "UUID", "-o", "value", src)
	if err != nil {
		return x, card, err
	}
	// The media folder belongs to whom it belongs here.
	if st, err := os.Stat(c.Paths.Media); err == nil {
		if sys, ok := statOwner(st); ok && c.Chown != nil {
			_ = c.Chown(filepath.Join(tmp, "media"), sys.uid, sys.gid)
		}
	}
	if _, err := run("chcon", "system_u:object_r:var_t:s0", tmp); err != nil {
		return x, card, err
	}
	for _, sv := range Subvolumes {
		if fi, err := root.Lstat(sv); err != nil || !fi.IsDir() {
			continue // Ensure makes it
		}
		if _, err := run("chcon", "-h", MediaContext, filepath.Join(tmp, sv)); err != nil {
			return x, card, err
		}
	}
	return Pool{Name: name, Title: card.Title, UUID: strings.TrimSpace(out), Layout: layout}, card, nil
}

// layoutOf is the layout most of the pool is stored in.
func layoutOf(df string) string {
	type best struct {
		kind string
		size uint64
	}
	var data, meta best
	for _, m := range rawDfRE.FindAllStringSubmatch(df, -1) {
		n, _ := strconv.ParseUint(m[3], 10, 64)
		b := &data
		switch m[1] {
		case "Metadata":
			b = &meta
		case "System":
			continue
		}
		if n >= b.size {
			*b = best{strings.ToLower(m[2]), n}
		}
	}
	return fmt.Sprintf("btrfs %s/%s", data.kind, meta.kind)
}
