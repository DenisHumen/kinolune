// SPDX-License-Identifier: MPL-2.0

// Package archive makes a media archive of disks of different sizes
// (DIST-023, ADR «Медиа-архив»): every disk has a filesystem of its own,
// mergerfs shows them as one folder in the media folder, and SnapRAID keeps
// on the largest disk what brings back the files of any one that dies.
//
// It is no storage.Pool: there are no versions, shared folders or backups in
// it, only films, shows and music, which are written once. Files are safe
// from the night after they came.
package archive

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Paths where archives live; tests point them into a temporary directory.
type Paths struct {
	// Units: systemd units (/etc/systemd/system).
	Units string
	// Conf: <name>.json, which disks an archive has, and <name>.conf of
	// SnapRAID (/etc/alpha/archive).
	Conf string
	// Disks: the disks are mounted in <Disks>/<name>/<slot>.
	Disks string
	// Media: the archive is <Media>/<name>.
	Media string
	// State: SnapRAID's list of files and what the last run said.
	State string
	// Work: temporary mounts and logs of runs.
	Work string
	// ByUUID: udev's links ("" in tests: no udev).
	ByUUID string
}

// DefaultPaths are the paths on Kinolune OS.
var DefaultPaths = Paths{
	Units:  "/etc/systemd/system",
	Conf:   "/etc/alpha/archive",
	Disks:  "/var/srv/archive",
	Media:  "/var/srv/media",
	State:  "/var/lib/kinolune-archive",
	Work:   "/run/kinolune-archive",
	ByUUID: "/dev/disk/by-uuid",
}

// ParitySlot is the disk that protects the others; those are d1, d2, ….
const ParitySlot = "parity"

// MaxDisks with files. One disk of parity is not enough for more.
const MaxDisks = 8

// parityExtra: the parity file is a little larger than the fullest disk, and
// btrfs needs some room of its own.
const parityExtra = 1 << 30

// Disk of an archive.
type Disk struct {
	Slot string `json:"slot"`
	UUID string `json:"uuid"`
	Size uint64 `json:"size"`
}

// Archive is what the archive consists of; <Conf>/<name>.json and a copy on
// every disk.
type Archive struct {
	Name  string `json:"name"`
	Title string `json:"title,omitempty"`
	Disks []Disk `json:"disks"`
}

// Label is what people call the archive.
func (a Archive) Label() string {
	if a.Title != "" {
		return a.Title
	}
	return a.Name
}

func (a Archive) disk(slot string) *Disk {
	if i := slices.IndexFunc(a.Disks, func(d Disk) bool { return d.Slot == slot }); i >= 0 {
		return &a.Disks[i]
	}
	return nil
}

func (a Archive) data() []Disk {
	return slices.DeleteFunc(slices.Clone(a.Disks), func(d Disk) bool { return d.Slot == ParitySlot })
}

func (p Paths) dir(a Archive, slot string) string { return filepath.Join(p.Disks, a.Name, slot) }

// files is the folder of a disk that is shown in the archive. It is not the
// top of the disk: without the disk it does not exist, and nothing can be
// written past it onto the disk of the system.
func (p Paths) files(a Archive, slot string) string { return filepath.Join(p.dir(a, slot), "files") }

func (p Paths) mount(a Archive) string    { return filepath.Join(p.Media, a.Name) }
func (p Paths) specFile(n string) string  { return filepath.Join(p.Conf, n+".json") }
func (p Paths) raidConf(n string) string  { return filepath.Join(p.Conf, n+".conf") }
func (p Paths) stateFile(n string) string { return filepath.Join(p.State, n+".json") }
func (p Paths) logFile(n string) string   { return filepath.Join(p.Work, n+".log") }

func unitName(path string) string {
	return strings.ReplaceAll(strings.Trim(path, "/"), "/", "-") + ".mount"
}

// List reads the archives.
func List(p Paths) []Archive {
	files, _ := filepath.Glob(filepath.Join(p.Conf, "*.json"))
	out := []Archive{}
	for _, f := range files {
		var a Archive
		if b, err := os.ReadFile(f); err == nil && json.Unmarshal(b, &a) == nil && storage.ValidName(a.Name) == nil {
			out = append(out, a)
		}
	}
	return out
}

// Get returns the archive name.
func Get(p Paths, name string) (Archive, bool) {
	all := List(p)
	i := slices.IndexFunc(all, func(a Archive) bool { return a.Name == name })
	if i < 0 {
		return Archive{}, false
	}
	return all[i], true
}

// UUIDs of the filesystems of all archives: their disks are not free.
func UUIDs(p Paths) map[string]bool {
	out := map[string]bool{}
	for _, a := range List(p) {
		for _, d := range a.Disks {
			out[d.UUID] = true
		}
	}
	return out
}

// Plan is what disks give as an archive.
type Plan struct {
	// Capacity for files; Parity: which of the disks (its number in the
	// question) protects the others.
	Capacity uint64 `json:"capacity"`
	Parity   int    `json:"parity"`
}

// Codes of a refusal; the pages have words for them.
const (
	RefuseFew         = "archive_few_disks"
	RefuseMany        = "archive_many_disks"
	RefuseLarger      = "archive_disk_larger"
	RefuseSmaller     = "archive_disk_smaller"
	RefuseBusy        = "archive_busy"
	RefuseMissing     = "archive_disk_missing"
	RefuseNotProtects = "archive_not_protected"
)

func refuse(code string) error { return &storage.RefusedError{Code: code} }

// Compute plans an archive: the largest disk protects, the others hold files.
func Compute(sizes []uint64) (Plan, error) {
	switch {
	case len(sizes) < 2:
		return Plan{}, refuse(RefuseFew)
	case len(sizes) > MaxDisks+1:
		return Plan{}, refuse(RefuseMany)
	}
	var plan Plan
	for i, s := range sizes {
		if s < storage.MinDiskSize {
			return Plan{}, fmt.Errorf("a disk of %d bytes is too small", s)
		}
		plan.Capacity += s
		if s > sizes[plan.Parity] {
			plan.Parity = i
		}
	}
	plan.Capacity -= sizes[plan.Parity]
	return plan, nil
}

// Manager builds and changes archives.
type Manager struct {
	Run   storage.Runner
	Paths Paths
	// Chown sets the owner of a path (tests: no-op).
	Chown func(path string, uid, gid int) error
}

func (m *Manager) run(ctx context.Context, name string, args ...string) (string, error) {
	out, err := m.Run.Run(ctx, "", name, args...)
	if err != nil {
		return out, fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
	}
	return out, nil
}

// Create wipes disks and makes the archive name of them.
func (m *Manager) Create(ctx context.Context, name, title string, disks []storage.Disk) (a Archive, err error) {
	if err := storage.ValidName(name); err != nil {
		return a, err
	}
	sizes := make([]uint64, len(disks))
	for i, d := range disks {
		sizes[i] = d.Size
	}
	plan, err := Compute(sizes)
	if err != nil {
		return a, err
	}
	a = Archive{Name: name, Title: title}
	if _, ok := Get(m.Paths, name); ok || !emptyDir(m.Paths.mount(a)) {
		return a, refuse("name_taken")
	}
	slots := make([]string, len(disks))
	for i, n := 0, 0; i < len(disks); i++ {
		if slots[i] = ParitySlot; i != plan.Parity {
			n++
			slots[i] = "d" + strconv.Itoa(n)
		}
	}
	for i, d := range disks {
		uuid, err := m.format(ctx, a, slots[i], d)
		if err != nil {
			return a, err
		}
		a.Disks = append(a.Disks, Disk{Slot: slots[i], UUID: uuid, Size: d.Size})
	}
	slices.SortFunc(a.Disks, func(x, y Disk) int { return strings.Compare(x.Slot, y.Slot) })
	if err := m.write(ctx, a); err != nil {
		return a, err
	}
	if err := m.up(ctx, a); err != nil {
		return a, err
	}
	return a, m.Start(ctx, a, JobSync)
}

// emptyDir: nothing is there, or an empty folder.
func emptyDir(dir string) bool {
	entries, err := os.ReadDir(dir)
	return errors.Is(err, os.ErrNotExist) || err == nil && len(entries) == 0
}

// format makes the filesystem of a slot on disk d and its folder.
func (m *Manager) format(ctx context.Context, a Archive, slot string, d storage.Disk) (string, error) {
	if _, err := m.run(ctx, "wipefs", "-a", d.Path); err != nil {
		return "", err
	}
	// Not "kinolune-…": those are disks of pools (storage.FindPools).
	if _, err := m.run(ctx, "mkfs.btrfs", "-f", "-K", "-L", "archive-"+a.Name+"-"+slot, "-d", "single", "-m", "dup", d.Path); err != nil {
		return "", err
	}
	uuid, err := storage.NewFilesystem(ctx, m.Run, storage.Paths{ByUUID: m.Paths.ByUUID}, d.Path)
	if err != nil {
		return "", err
	}
	tmp := filepath.Join(m.Paths.Work, "new")
	if err := os.MkdirAll(tmp, 0o700); err != nil {
		return "", err
	}
	if _, err := m.run(ctx, "mount", d.Path, tmp); err != nil {
		return "", err
	}
	err = m.layOut(ctx, tmp, slot)
	if _, e := m.run(ctx, "umount", tmp); err == nil {
		err = e
	}
	_ = os.Remove(tmp)
	return uuid, err
}

func (m *Manager) layOut(ctx context.Context, top, slot string) error {
	if slot == ParitySlot {
		// The parity is written over and over in place: with copies on write
		// and checksums it would fall into pieces, and it has its own sums.
		dir := filepath.Join(top, "parity")
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return err
		}
		_, err := m.run(ctx, "chattr", "+C", dir)
		return err
	}
	dir := filepath.Join(top, "files")
	if err := os.MkdirAll(dir, 0o775); err != nil {
		return err
	}
	if _, err := m.run(ctx, "chcon", storage.MediaContext, dir); err != nil {
		return err
	}
	return m.likeMedia(dir)
}

// likeMedia gives a folder the owner of the media folder. Not its mode: with a
// storage the media folder itself may be closed.
func (m *Manager) likeMedia(dir string) error {
	st, err := os.Stat(m.Paths.Media)
	if err != nil {
		return err
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); ok && m.Chown != nil {
		if err := m.Chown(dir, int(sys.Uid), int(sys.Gid)); err != nil {
			return err
		}
	}
	return os.Chmod(dir, 0o775|os.ModeSetgid)
}

// write saves the archive, SnapRAID's configuration and the units.
func (m *Manager) write(ctx context.Context, a Archive) error {
	p := m.Paths
	for _, dir := range []string{p.Conf, p.State, p.Work} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
	}
	spec, err := json.MarshalIndent(a, "", "  ")
	if err != nil {
		return err
	}
	files := map[string]string{
		p.specFile(a.Name):                           string(spec) + "\n",
		p.raidConf(a.Name):                           p.config(a),
		filepath.Join(p.Units, unitName(p.mount(a))): p.archiveUnit(a),
	}
	for _, d := range a.Disks {
		files[filepath.Join(p.Units, unitName(p.dir(a, d.Slot)))] = p.diskUnit(a, d)
		if err := os.MkdirAll(p.dir(a, d.Slot), 0o755); err != nil {
			return err
		}
	}
	// The mount point is made here, as for a pool (SELinux).
	if err := os.MkdirAll(p.mount(a), 0o755); err != nil {
		return err
	}
	for path, text := range files {
		if err := writeFile(path, text); err != nil {
			return err
		}
	}
	_, err = m.run(ctx, "systemctl", "daemon-reload")
	return err
}

func writeFile(path, text string) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(text), 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// config is snapraid.conf.
func (p Paths) config(a Archive) string {
	var b strings.Builder
	b.WriteString("# Made by the Kinolune admin (DIST-023).\n")
	fmt.Fprintf(&b, "parity %s\n", filepath.Join(p.dir(a, ParitySlot), "parity", "snapraid.parity"))
	// The list of files: here and on every disk with files.
	fmt.Fprintf(&b, "content %s\n", filepath.Join(p.State, a.Name+".content"))
	for _, d := range a.data() {
		fmt.Fprintf(&b, "content %s\n", filepath.Join(p.dir(a, d.Slot), "snapraid.content"))
	}
	for _, d := range a.data() {
		fmt.Fprintf(&b, "data %s %s\n", d.Slot, p.files(a, d.Slot))
	}
	// What is there for a moment only.
	b.WriteString("exclude *.part\nexclude *.partial\nexclude *.!qB\nexclude *.crdownload\nexclude /.recycle/\nautosave 500\n")
	return b.String()
}

// diskUnit mounts a disk. A disk that does not come up stops nothing.
func (p Paths) diskUnit(a Archive, d Disk) string {
	return "# Made by the Kinolune admin (DIST-023). Remove the archive there.\n[Unit]\n" +
		fmt.Sprintf("Description=Kinolune archive %s: disk %s\n\n[Mount]\nWhat=/dev/disk/by-uuid/%s\nWhere=%s\n", a.Name, d.Slot, d.UUID, p.dir(a, d.Slot)) +
		"Type=btrfs\nOptions=noatime,nosuid,nodev,noexec\nLazyUnmount=yes\nTimeoutSec=90\n\n[Install]\nWantedBy=multi-user.target\n"
}

// archiveUnit shows the disks as one folder. New files go where their folder
// is already, as long as there is room: a season stays on one disk and wakes
// only that one.
func (p Paths) archiveUnit(a Archive) string {
	var units, dirs []string
	for _, d := range a.data() {
		units = append(units, unitName(p.dir(a, d.Slot)))
		// Not from "/": systemd would tie the archive to the first disk then and
		// take all of it down when that one dies. It mounts from the top folder.
		dirs = append(dirs, strings.TrimPrefix(p.files(a, d.Slot), "/"))
	}
	return "# Made by the Kinolune admin (DIST-023). Remove the archive there.\n[Unit]\n" +
		fmt.Sprintf("Description=Kinolune archive %s\nWants=%[2]s\nAfter=%[2]s\n\n[Mount]\nWhat=%s\nWhere=%s\n",
			a.Name, strings.Join(units, " "), strings.Join(dirs, ":"), p.mount(a)) +
		"Type=mergerfs\nOptions=" + mergerfsOptions + ",fsname=archive-" + a.Name +
		"\nTimeoutSec=90\n\n[Install]\nWantedBy=multi-user.target\n"
}

const mergerfsOptions = "category.create=mspmfs,minfreespace=1G,moveonenospc=true,cache.files=auto-full,dropcacheonclose=true,allow_other,nosuid,nodev,noexec"

// up starts the mounts of an archive.
func (m *Manager) up(ctx context.Context, a Archive) error {
	var units []string
	for _, d := range a.Disks {
		units = append(units, unitName(m.Paths.dir(a, d.Slot)))
	}
	units = append(units, unitName(m.Paths.mount(a)))
	if _, err := m.run(ctx, "systemctl", append([]string{"enable", "--now"}, units...)...); err != nil {
		return err
	}
	return m.copySpec(a)
}

// copySpec leaves on every disk a note of what it belongs to.
func (m *Manager) copySpec(a Archive) error {
	spec, err := json.Marshal(a)
	if err != nil {
		return err
	}
	for _, d := range a.Disks {
		dir := m.Paths.dir(a, d.Slot)
		if m.mounted(dir) {
			if err := writeFile(filepath.Join(dir, noteFile), string(spec)+"\n"); err != nil {
				return err
			}
		}
	}
	return nil
}

func (m *Manager) mounted(dir string) bool { return isMount(dir) }

// isMount: dir is the top of a mounted filesystem (tests replace it).
var isMount = func(dir string) bool {
	var here, up syscall.Stat_t
	return syscall.Stat(dir, &here) == nil && syscall.Stat(filepath.Dir(dir), &up) == nil && here.Dev != up.Dev
}

// Add gives the archive one more disk.
func (m *Manager) Add(ctx context.Context, name string, d storage.Disk) error {
	a, err := m.ready(ctx, name, "")
	if err != nil {
		return err
	}
	if len(a.data()) >= MaxDisks {
		return refuse(RefuseMany)
	}
	if d.Size > a.disk(ParitySlot).Size {
		return refuse(RefuseLarger)
	}
	n := 1
	for ; a.disk("d"+strconv.Itoa(n)) != nil; n++ {
	}
	slot := "d" + strconv.Itoa(n)
	uuid, err := m.format(ctx, a, slot, d)
	if err != nil {
		return err
	}
	a.Disks = append(a.Disks, Disk{Slot: slot, UUID: uuid, Size: d.Size})
	if err := m.write(ctx, a); err != nil {
		return err
	}
	if err := m.up(ctx, a); err != nil {
		return err
	}
	// The archive is not mounted anew: somebody may be watching a film.
	if err := showDisk(m.Paths.mount(a), m.Paths.files(a, slot)); err != nil {
		return fmt.Errorf("the new disk shows after a restart: %w", err)
	}
	return m.Start(ctx, a, JobSync)
}

// showDisk makes a mounted archive read and write the folder dir of a disk.
var showDisk = func(mount, dir string) error {
	const attr = "user.mergerfs.branches"
	control := filepath.Join(mount, ".mergerfs")
	buf := make([]byte, 64<<10)
	n, err := syscall.Getxattr(control, attr, buf)
	if err != nil {
		return err
	}
	if change := withBranch(string(buf[:n]), dir); change != "" {
		return syscall.Setxattr(control, attr, []byte(change), 0)
	}
	return nil
}

// withBranch is what to tell mergerfs ("PATH=RW:…") so that dir is among its
// branches and may be written, "" for nothing. A dying disk refuses a write,
// and mergerfs keeps it read-only from then on, the new disk in its place too.
//
// The unit names them without the first "/": a disk that is there twice makes
// mergerfs delete a folder twice and report the second time as a failure.
func withBranch(branches, dir string) string {
	all := strings.Split(branches, ":")
	for i, b := range all {
		at, mode, _ := strings.Cut(b, "=")
		if strings.TrimPrefix(at, "/") != strings.TrimPrefix(dir, "/") {
			continue
		}
		rest, readOnly := strings.CutPrefix(mode, "RO")
		if !readOnly {
			return ""
		}
		all[i] = at + "=RW" + rest
		return strings.Join(all, ":")
	}
	return "+>" + dir
}

// ready returns the archive when no job runs in it and every disk but that of
// slot is there.
func (m *Manager) ready(ctx context.Context, name, slot string) (Archive, error) {
	a, ok := Get(m.Paths, name)
	if !ok {
		return a, fmt.Errorf("no archive %q", name)
	}
	st := m.Status(ctx, a)
	if st.Job != "" {
		return a, refuse(RefuseBusy)
	}
	for _, d := range st.Disks {
		if d.State != DiskOK && d.Slot != slot {
			return a, refuse(RefuseMissing)
		}
	}
	return a, nil
}

// Replace puts disk d in place of the one in slot and brings its files back.
func (m *Manager) Replace(ctx context.Context, name, slot string, d storage.Disk) error {
	a, err := m.ready(ctx, name, slot)
	if err != nil {
		return err
	}
	old := a.disk(slot)
	if old == nil {
		return fmt.Errorf("no disk %q", slot)
	}
	st := loadState(m.Paths, a.Name)
	if slot == ParitySlot {
		for _, x := range a.data() {
			if d.Size < x.Size {
				return refuse(RefuseSmaller)
			}
		}
	} else {
		switch used, known := st.Used[slot]; {
		case d.Size > a.disk(ParitySlot).Size:
			return refuse(RefuseLarger)
		case known && d.Size < used+used/20+parityExtra, !known && d.Size < old.Size:
			return refuse(RefuseSmaller)
		}
		if st.LastSync.IsZero() {
			return refuse(RefuseNotProtects)
		}
	}
	// The old one may still answer, or hang: it is let go without waiting.
	unit := unitName(m.Paths.dir(a, slot))
	if _, err := m.run(ctx, "systemctl", "stop", unit); err != nil && m.mounted(m.Paths.dir(a, slot)) {
		return err
	}
	_, _ = m.run(ctx, "systemctl", "reset-failed", unit)
	uuid, err := m.format(ctx, a, slot, d)
	if err != nil {
		return err
	}
	old.UUID, old.Size = uuid, d.Size
	// Said before the disk is in place: an empty disk must not pass for one
	// whose files were deleted, whatever happens now.
	st.Restore, st.Error = slot, ""
	if err := saveState(m.Paths, a.Name, st); err != nil {
		return err
	}
	if err := m.write(ctx, a); err != nil {
		return err
	}
	if err := m.up(ctx, a); err != nil {
		return err
	}
	if slot != ParitySlot {
		if err := showDisk(m.Paths.mount(a), m.Paths.files(a, slot)); err != nil {
			return err
		}
	}
	return m.Start(ctx, a, JobRestore)
}

// SetTitle changes what people call the archive.
func (m *Manager) SetTitle(ctx context.Context, name, title string) error {
	a, ok := Get(m.Paths, name)
	if !ok {
		return fmt.Errorf("no archive %q", name)
	}
	a.Title = title
	if err := m.write(ctx, a); err != nil {
		return err
	}
	return m.copySpec(a)
}

// TakeOff forgets the archive. Its disks keep their files, each readable on
// any computer with Linux, or become empty.
func (m *Manager) TakeOff(ctx context.Context, name string, erase bool) error {
	a, ok := Get(m.Paths, name)
	if !ok {
		return fmt.Errorf("no archive %q", name)
	}
	if m.Status(ctx, a).Job != "" {
		return refuse(RefuseBusy)
	}
	mount := unitName(m.Paths.mount(a))
	if _, err := m.run(ctx, "systemctl", "stop", mount); err != nil || m.mounted(m.Paths.mount(a)) {
		return storage.ErrInUse
	}
	units := []string{mount}
	var devices []string
	for _, d := range a.Disks {
		dir := m.Paths.dir(a, d.Slot)
		units = append(units, unitName(dir))
		if _, err := m.run(ctx, "systemctl", "stop", unitName(dir)); err != nil || m.mounted(dir) {
			_, _ = m.run(ctx, "systemctl", "start", mount)
			return storage.ErrInUse
		}
		if real, err := filepath.EvalSymlinks(filepath.Join(m.Paths.ByUUID, d.UUID)); err == nil {
			devices = append(devices, real)
		}
	}
	_, _ = m.run(ctx, "systemctl", append([]string{"disable"}, units...)...)
	for _, u := range units {
		_ = os.Remove(filepath.Join(m.Paths.Units, u))
	}
	for _, f := range []string{m.Paths.specFile(name), m.Paths.raidConf(name), m.Paths.stateFile(name),
		filepath.Join(m.Paths.State, name+".content"), filepath.Join(m.Paths.State, name+".content.lock"), m.Paths.logFile(name)} {
		_ = os.Remove(f)
	}
	// Folders of mounts only: never what is in them.
	for _, d := range a.Disks {
		_ = os.Remove(m.Paths.dir(a, d.Slot))
	}
	_ = os.Remove(filepath.Join(m.Paths.Disks, name))
	_ = os.Remove(m.Paths.mount(a))
	_, err := m.run(ctx, "systemctl", "daemon-reload")
	if erase {
		for _, dev := range devices {
			if _, e := m.run(ctx, "wipefs", "-a", dev); e != nil {
				err = errors.Join(err, e)
			}
		}
	}
	return err
}

// now is the clock (tests replace it).
var now = time.Now
