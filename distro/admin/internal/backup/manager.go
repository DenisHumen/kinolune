// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"math/rand/v2"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Places. The run folder has no dash: systemd would escape it in the names
// of mount units.
const (
	DefaultRunDir = "/run/alphabackup"
	DefaultCache  = "/var/cache/alpha-backup"
	// sourceRoot: every snapshot is bind-mounted here before it is copied.
	// restic compares with the last copy by path, so it must not change.
	sourceRoot = "/run/alphabackup/src"
	// systemSource: what this NAS is (who its users are).
	systemSource = "system"
)

// Manager keeps the targets and runs the jobs.
type Manager struct {
	Run       storage.Runner
	Restic    Restic
	Snapshots *snapshots.Manager
	Notices   snapshots.Notices
	// Dir: settings and keys, root only. RunDir: mounts, locks, progress.
	// Cache: restic's. RuntimeUnits: mount units of disks.
	Dir, RunDir, Cache, RuntimeUnits string
	// Users: personal folders. Passwd, Group: account files.
	Users         string
	Passwd, Group []string
	Hostname      func() (string, error)
	Log           *slog.Logger
	Now           func() time.Time
	// Present: the disk with this filesystem is connected (nil: /dev/disk).
	Present func(uuid string) bool
}

// New manager for the real system.
func New(run storage.Runner, s *snapshots.Manager, n snapshots.Notices, log *slog.Logger) *Manager {
	return &Manager{Run: run, Restic: ExecRestic, Snapshots: s, Notices: n, Dir: snapshots.DefaultDir, RunDir: DefaultRunDir,
		Cache: DefaultCache, RuntimeUnits: "/run/systemd/system", Users: samba.UsersDir,
		Passwd: []string{"/etc/passwd", "/usr/lib/passwd"}, Group: []string{"/etc/group", "/usr/lib/group"},
		Hostname: os.Hostname, Log: log}
}

func (m *Manager) now() time.Time {
	if m.Now != nil {
		return m.Now()
	}
	return time.Now()
}

func (m *Manager) log() *slog.Logger {
	if m.Log != nil {
		return m.Log
	}
	return slog.New(slog.DiscardHandler)
}

func (m *Manager) run(ctx context.Context, name string, args ...string) (string, error) {
	return m.Run.Run(ctx, "", name, args...)
}

func randInt(n int) int { return rand.IntN(n) }

// locked runs f alone: one job at a time, and nobody unmounts another's
// disk. With wait it queues, else ErrBusy.
func (m *Manager) locked(wait bool, f func() error) error {
	if err := os.MkdirAll(m.RunDir, 0o700); err != nil {
		return err
	}
	lf, err := os.OpenFile(filepath.Join(m.RunDir, "lock"), os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	defer lf.Close()
	how := syscall.LOCK_EX
	if !wait {
		how |= syscall.LOCK_NB
	}
	if err := syscall.Flock(int(lf.Fd()), how); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return fmt.Errorf("%w: a backup or a restore is running", ErrBusy)
		}
		return err
	}
	return f()
}

// NASName is the folder of this NAS on a disk.
func (m *Manager) NASName() string {
	h, _ := m.Hostname()
	h, _, _ = strings.Cut(h, ".")
	h = strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '-' || r == '_' {
			return r
		}
		return -1
	}, h)
	if h = strings.TrimLeft(h, "-"); h == "" || h == "localhost" {
		return "kinolune"
	}
	return h
}

// --- disks -----------------------------------------------------------------------------

func (m *Manager) mountPoint(id string) string { return filepath.Join(m.RunDir, "disk"+id) }

func (m *Manager) present(uuid string) bool {
	if m.Present != nil {
		return m.Present(uuid)
	}
	_, err := os.Stat("/dev/disk/by-uuid/" + uuid)
	return err == nil
}

type blockDev struct {
	UUID        string     `json:"uuid"`
	FSType      string     `json:"fstype"`
	RO          bool       `json:"ro"`
	MountPoints []string   `json:"mountpoints"`
	Children    []blockDev `json:"children"`
}

var filesystems = []string{"btrfs", "ext4", "xfs", "exfat", "vfat", "ntfs"}

// checkDisk refuses a filesystem that is in use, a pool's or unknown: never
// trusting the daemon's list.
func (m *Manager) checkDisk(ctx context.Context, uuid string) error {
	if storage.PoolUUIDs(m.Snapshots.Paths)[uuid] {
		return fmt.Errorf("%w: this disk belongs to a pool", ErrInvalid)
	}
	out, err := m.run(ctx, "lsblk", "-J", "-o", "NAME,UUID,FSTYPE,RO,MOUNTPOINTS")
	if err != nil {
		return err
	}
	var r struct {
		Devices []blockDev `json:"blockdevices"`
	}
	if err := json.Unmarshal([]byte(out), &r); err != nil {
		return fmt.Errorf("lsblk: %w", err)
	}
	var found *blockDev
	busy := false
	var walk func(ds []blockDev)
	walk = func(ds []blockDev) {
		for i, d := range ds {
			if d.UUID == uuid {
				found = &ds[i]
				busy = busy || slices.ContainsFunc(d.MountPoints, func(s string) bool { return s != "" })
			}
			walk(d.Children)
		}
	}
	walk(r.Devices)
	switch {
	case found == nil:
		return failed(FailDisk, "the disk is not connected")
	case !slices.Contains(filesystems, found.FSType):
		return invalid("filesystem %q cannot hold copies: format the disk", found.FSType)
	case found.RO:
		return invalid("the disk is read-only")
	case busy:
		return fmt.Errorf("%w: the disk is mounted, unmount it first", ErrBusy)
	}
	return nil
}

func (m *Manager) mountUnit(id string) string {
	return strings.ReplaceAll(strings.Trim(m.mountPoint(id), "/"), "/", "-") + ".mount"
}

// withDisk mounts the disk of t (systemd does it: this process has no access
// to disks) only for the time of f.
func (m *Manager) withDisk(ctx context.Context, t Target, f func() error) (err error) {
	if t.Kind != KindUSB {
		return f()
	}
	if !m.present(t.Disk) {
		return failed(FailDisk, "the disk is not connected")
	}
	at, unit := m.mountPoint(t.ID), m.mountUnit(t.ID)
	if err := os.MkdirAll(at, 0o700); err != nil {
		return err
	}
	text := fmt.Sprintf("# Made by the Kinolune admin (DIST-027), for one job.\n[Unit]\nDescription=Kinolune backup disk\n\n[Mount]\nWhat=/dev/disk/by-uuid/%s\nWhere=%s\nOptions=nosuid,nodev,noexec,noatime\nTimeoutSec=60\n", t.Disk, at)
	file := filepath.Join(m.RuntimeUnits, unit)
	if err := samba.WriteAtomic(file, []byte(text), 0o644); err != nil {
		return err
	}
	if _, err := m.run(ctx, "systemctl", "daemon-reload"); err != nil {
		return err
	}
	if _, err := m.run(ctx, "systemctl", "start", unit); err != nil {
		return failed(FailDisk, "the disk does not mount: %w", err)
	}
	defer func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Minute)
		defer cancel()
		if _, e := m.run(ctx, "systemctl", "stop", unit); e != nil && err == nil {
			err = failed(FailDisk, "the disk does not unmount: %w", e)
		}
		_ = os.Remove(file)
		_, _ = m.run(ctx, "systemctl", "daemon-reload")
		_ = os.Remove(at)
	}()
	// The disk may come from anywhere: a link in place of our folder would
	// send root's writes elsewhere.
	for _, d := range []string{filepath.Join(at, Folder), filepath.Join(at, Folder, t.Folder)} {
		if st, err := os.Lstat(d); err == nil && !st.IsDir() {
			return failed(FailDisk, "%q on the disk is not a folder", filepath.Base(d))
		}
	}
	return f()
}

// Scan lists the NAS folders with copies on the disk.
func (m *Manager) Scan(ctx context.Context, uuid string) ([]string, error) {
	if !uuidRE.MatchString(uuid) {
		return nil, invalid("choose a disk")
	}
	out := []string{}
	err := m.locked(false, func() error {
		if err := m.checkDisk(ctx, uuid); err != nil {
			return err
		}
		t := Target{ID: newID(), Spec: Spec{Kind: KindUSB, Disk: uuid, Folder: "x"}}
		return m.withDisk(ctx, t, func() error {
			base := filepath.Join(m.mountPoint(t.ID), Folder)
			es, _ := os.ReadDir(base)
			for _, e := range es {
				if st, err := os.Lstat(filepath.Join(base, e.Name(), "config")); err == nil && st.Mode().IsRegular() && folderRE.MatchString(e.Name()) {
					out = append(out, e.Name())
				}
			}
			return nil
		})
	})
	return out, err
}

// --- targets ---------------------------------------------------------------------------

// Create a target: a new repository with the machine key and the recovery
// key, which is returned and kept nowhere.
func (m *Manager) Create(ctx context.Context, s Spec, sec Secret) (View, string, error) {
	if s.Kind == KindUSB && s.Folder == "" {
		s.Folder = m.NASName()
	}
	t, err := m.prepare(ctx, s, sec)
	if err != nil {
		return View{}, "", err
	}
	recovery := newRecoveryKey()
	keyFile := m.file("keys", t.ID)
	err = m.locked(false, func() error {
		return m.withDisk(ctx, t, func() error {
			if t.Kind == KindS3 {
				if t.Warnings, err = m.s3probe(ctx, t, sec); err != nil {
					return err
				}
			}
			if err := writeSecret(keyFile, newMachineKey()); err != nil {
				return err
			}
			env, err := m.env(ctx, t, sec, keyFile)
			if err != nil {
				return err
			}
			err = m.Restic(ctx, env, nil, "cat", "config", "--no-lock")
			if code := ErrorCode(err); err == nil || code == FailKey {
				return ErrExists
			} else if code != FailMissing {
				return err
			}
			if t.Kind == KindUSB {
				if err := os.MkdirAll(m.repository(t), 0o700); err != nil {
					return err
				}
			}
			if err := m.Restic(ctx, env, nil, "init"); err != nil {
				return err
			}
			if t.RecoveryID, err = m.addKey(ctx, env, recovery); err != nil {
				if t.Kind == KindUSB {
					_ = os.RemoveAll(m.repository(t))
				}
				return err
			}
			return nil
		})
	})
	if err != nil {
		m.forgetTarget(t.ID)
		return View{}, "", err
	}
	t.Tail = recovery[len(recovery)-groupLen:]
	if err := m.store(t, sec); err != nil {
		return View{}, "", err
	}
	m.log().Info("backup target made", "id", t.ID, "kind", t.Kind, "warnings", t.Warnings)
	v := View{Target: t, Status: m.status(t.ID)}
	v.Tail = ""
	return v, recovery, nil
}

// Connect to copies that exist, with their recovery key: on a new machine
// after the old one is lost. The job stays off until the owner turns it on.
func (m *Manager) Connect(ctx context.Context, s Spec, sec Secret, recovery string) (View, error) {
	key, err := NormalizeKey(recovery)
	if err != nil {
		return View{}, err
	}
	s.Sources, s.Every, s.At, s.Enabled = []string{SourceUsers}, Daily, "03:00", false
	t, err := m.prepare(ctx, s, sec)
	if err != nil {
		return View{}, err
	}
	t.Confirmed = true
	st := Status{}
	keyFile := m.file("keys", t.ID)
	err = m.locked(false, func() error {
		return m.withDisk(ctx, t, func() error {
			if t.Kind == KindS3 {
				if t.Warnings, err = m.s3probe(ctx, t, sec); err != nil {
					return err
				}
			}
			return m.withFile(key, func(p string) error {
				env, err := m.env(ctx, t, sec, p)
				if err != nil {
					return err
				}
				if st.Copies, err = m.copies(ctx, env); err != nil {
					return err
				}
				ks, err := m.keys(ctx, env)
				if err != nil {
					return err
				}
				for _, k := range ks {
					if k.Current {
						t.RecoveryID = k.ID
					}
				}
				machine := newMachineKey()
				if err := writeSecret(keyFile, machine); err != nil {
					return err
				}
				_, err = m.addKey(ctx, env, strings.TrimSpace(string(machine)))
				return err
			})
		})
	})
	if err != nil {
		m.forgetTarget(t.ID)
		return View{}, err
	}
	if len(st.Copies) > 0 {
		st.Success = st.Copies[0].Time
	}
	if err := m.saveStatus(t.ID, st); err != nil {
		return View{}, err
	}
	if err := m.store(t, sec); err != nil {
		return View{}, err
	}
	m.log().Info("connected to copies", "id", t.ID, "kind", t.Kind, "copies", len(st.Copies))
	return View{Target: t, Status: m.status(t.ID)}, nil
}

func (m *Manager) prepare(ctx context.Context, s Spec, sec Secret) (Target, error) {
	if err := s.Check(); err != nil {
		return Target{}, err
	}
	t := Target{ID: newID(), Spec: s, Created: m.now().UTC().Truncate(time.Second)}
	for _, o := range m.Targets() {
		if m.samePlace(o, t) {
			return Target{}, ErrExists
		}
	}
	if s.Kind == KindS3 {
		return t, sec.check()
	}
	return t, m.checkDisk(ctx, s.Disk)
}

func (m *Manager) samePlace(a, b Target) bool {
	b.ID = a.ID
	return a.Kind == b.Kind && a.Disk == b.Disk && m.repository(a) == m.repository(b)
}

func (m *Manager) store(t Target, sec Secret) error {
	if t.Kind == KindS3 {
		if err := writeSecret(m.file("secrets", t.ID+".json"), sec); err != nil {
			return err
		}
	}
	return m.saveTarget(t)
}

func (m *Manager) secret(t Target) (Secret, error) {
	var sec Secret
	if t.Kind != KindS3 {
		return sec, nil
	}
	return sec, readJSON(m.file("secrets", t.ID+".json"), &sec)
}

func (m *Manager) forgetTarget(id string) {
	for _, f := range []string{m.file("targets", id+".json"), m.file("keys", id), m.file("secrets", id+".json"), m.file("state", id+".json")} {
		_ = os.Remove(f)
	}
	_ = os.RemoveAll(filepath.Join(m.Cache, id))
}

// Confirm that the owner wrote the recovery key down: its last group.
func (m *Manager) Confirm(id, group string) error {
	t, err := m.Target(id)
	if err != nil {
		return err
	}
	if t.Confirmed {
		return nil
	}
	typed := strings.NewReplacer("0", "O", "1", "I", "8", "B").Replace(strings.ToUpper(strings.TrimSpace(group)))
	if t.Tail == "" || typed != t.Tail {
		return invalid("this is not the last group of the key")
	}
	t.Confirmed, t.Tail = true, ""
	return m.saveTarget(t)
}

// Change what is copied and when.
func (m *Manager) Change(id string, sources []string, every, at string, enabled bool) error {
	t, err := m.Target(id)
	if err != nil {
		return err
	}
	t.Sources, t.Every, t.At, t.Enabled = sources, every, at, enabled
	if err := t.Check(); err != nil {
		return err
	}
	return m.saveTarget(t)
}

// Delete the target here. The copies stay where they are.
func (m *Manager) Delete(id string) error {
	if _, err := m.Target(id); err != nil {
		return err
	}
	return m.locked(false, func() error {
		m.forgetTarget(id)
		for _, k := range []string{"backup:", "stale:", "check:", "disk:"} {
			if m.Notices.Resolve != nil {
				m.Notices.Resolve(k + id)
			}
		}
		return nil
	})
}

// open runs f with the repository of t at hand.
func (m *Manager) open(ctx context.Context, t Target, f func(env []string) error) error {
	sec, err := m.secret(t)
	if err != nil {
		return err
	}
	if t.Kind == KindS3 {
		if err := m.s3reach(ctx, t, sec); err != nil {
			return err
		}
	}
	return m.withDisk(ctx, t, func() error {
		env, err := m.env(ctx, t, sec, m.file("keys", t.ID))
		if err != nil {
			return err
		}
		return f(env)
	})
}

// Renew the recovery key: the old one stops working. This helps when it is
// lost, not when it is stolen: the data key of the repository stays.
func (m *Manager) Renew(ctx context.Context, id string) (string, error) {
	t, err := m.Target(id)
	if err != nil {
		return "", err
	}
	key := newRecoveryKey()
	err = m.locked(false, func() error {
		return m.open(ctx, t, func(env []string) error {
			fresh, err := m.addKey(ctx, env, key)
			if err != nil {
				return err
			}
			old := t.RecoveryID
			t.RecoveryID, t.Tail, t.Confirmed = fresh, key[len(key)-groupLen:], false
			if err := m.saveTarget(t); err != nil {
				return err
			}
			if old == "" {
				return nil
			}
			return m.Restic(ctx, env, nil, "key", "remove", old)
		})
	})
	if err != nil {
		return "", err
	}
	return key, nil
}

// --- what this NAS is ------------------------------------------------------------------

// Manifest goes with every copy: it tells a new machine who the files
// belong to. No passwords.
type Manifest struct {
	Host   string          `json:"host"`
	Users  map[string]int  `json:"users"`
	Groups map[string]int  `json:"groups"`
	People []Person        `json:"people"`
	Shares *samba.Settings `json:"shares,omitempty"`
	Pools  []string        `json:"pools"`
}

// Person is a user to create on a new machine.
type Person struct {
	Name     string `json:"name"`
	FullName string `json:"full_name,omitempty"`
}

func (m *Manager) accounts() (Manifest, error) {
	mf := Manifest{Users: map[string]int{}, Groups: map[string]int{}, People: []Person{}, Pools: []string{}}
	read := func(files []string, each func(f []string, id int)) error {
		for i, name := range files {
			b, err := os.ReadFile(name)
			if err != nil {
				if i > 0 && errors.Is(err, fs.ErrNotExist) {
					continue
				}
				return err
			}
			for _, l := range strings.Split(string(b), "\n") {
				f := strings.Split(l, ":")
				var id int
				if len(f) < 3 {
					continue
				}
				if _, err := fmt.Sscanf(f[2], "%d", &id); err == nil {
					each(f, id)
				}
			}
		}
		return nil
	}
	err := read(m.Passwd, func(f []string, id int) {
		if _, ok := mf.Users[f[0]]; ok || len(f) < 5 {
			return
		}
		mf.Users[f[0]] = id
		if id >= 1000 && id < 60000 {
			full, _, _ := strings.Cut(f[4], ",")
			mf.People = append(mf.People, Person{Name: f[0], FullName: full})
		}
	})
	if err != nil {
		return mf, err
	}
	return mf, read(m.Group, func(f []string, id int) {
		if _, ok := mf.Groups[f[0]]; !ok {
			mf.Groups[f[0]] = id
		}
	})
}

func (m *Manager) manifest(ctx context.Context, env []string, id string) (Manifest, error) {
	var out bytes.Buffer
	var mf Manifest
	if err := m.Restic(ctx, env, &out, "dump", id, path.Join(sourceRoot, systemSource, "manifest.json")); err != nil {
		return mf, err
	}
	return mf, json.Unmarshal(out.Bytes(), &mf)
}

// Inspection of a copy before restoring from it.
type Inspection struct {
	Copy Copy `json:"copy"`
	// Missing: people whose files are in the copy and who are not users
	// here. They are created first, with new passwords.
	Missing []Person `json:"missing_users"`
}

// Inspect a copy.
func (m *Manager) Inspect(ctx context.Context, id, copyID string) (Inspection, error) {
	in := Inspection{Missing: []Person{}}
	t, err := m.Target(id)
	if err != nil {
		return in, err
	}
	if in.Copy, err = m.copyOf(t, copyID); err != nil {
		return in, err
	}
	err = m.locked(false, func() error {
		return m.open(ctx, t, func(env []string) error {
			mf, err := m.manifest(ctx, env, copyID)
			if err != nil {
				return err
			}
			here, err := m.accounts()
			if err != nil {
				return err
			}
			for _, p := range mf.People {
				if _, ok := here.Users[p.Name]; !ok {
					in.Missing = append(in.Missing, p)
				}
			}
			return nil
		})
	})
	return in, err
}

func (m *Manager) copyOf(t Target, copyID string) (Copy, error) {
	if !copyRE.MatchString(copyID) {
		return Copy{}, invalid("bad copy id")
	}
	for _, c := range m.status(t.ID).Copies {
		if c.ID == copyID {
			return c, nil
		}
	}
	return Copy{}, fmt.Errorf("%w: no such copy", ErrNotFound)
}

// Sources this NAS can copy now.
func (m *Manager) Sources() []string {
	out := []string{SourceUsers}
	for _, s := range m.Snapshots.List() {
		out = append(out, s.Pool+"/"+s.Subvolume)
	}
	return out
}

// Start a job now (alpha-backup@<id>.service); it queues behind another.
func (m *Manager) Start(ctx context.Context, id string) error {
	t, err := m.Target(id)
	if err != nil {
		return err
	}
	if !t.Confirmed {
		return invalid("confirm the recovery key first")
	}
	_, err = m.run(ctx, "systemctl", "start", "--no-block", "alpha-backup@"+id+".service")
	return err
}

// StartRestore queues a restore (alpha-restore@<id>.service).
func (m *Manager) StartRestore(ctx context.Context, r Restore) (Restore, error) {
	t, err := m.Target(r.Target)
	if err != nil {
		return r, err
	}
	in, err := m.Inspect(ctx, r.Target, r.Copy)
	if err != nil {
		return r, err
	}
	if !slices.Contains(in.Copy.Sources, r.Source) {
		return r, invalid("%q is not in this copy", r.Source)
	}
	if r.Source == SourceUsers {
		if len(in.Missing) > 0 {
			return r, fmt.Errorf("%w: create the users first: %s", ErrBusy, names(in.Missing))
		}
		r.Pool, r.Subvolume = "", ""
	} else if !slices.Contains(m.Sources(), r.Pool+"/"+r.Subvolume) {
		return r, invalid("choose a pool to restore to")
	}
	r.ID, r.Name, r.State, r.Started = newID(), t.Name, "queued", m.now().UTC().Truncate(time.Second)
	if err := m.saveRestore(r); err != nil {
		return r, err
	}
	_, err = m.run(ctx, "systemctl", "start", "--no-block", "alpha-restore@"+r.ID+".service")
	return r, err
}

func names(ps []Person) string {
	var s []string
	for _, p := range ps {
		s = append(s, p.Name)
	}
	return strings.Join(s, ", ")
}
