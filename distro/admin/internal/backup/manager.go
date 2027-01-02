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
	Run    storage.Runner
	Restic Restic
	SSH    SSH
	Server MediaServer
	// Askpass: the program that hands ssh a password, once.
	Askpass   string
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
	// Watch: how often the disk is looked at during a job (0: 15 s).
	Watch time.Duration
}

// New manager for the real system.
func New(run storage.Runner, s *snapshots.Manager, n snapshots.Notices, log *slog.Logger) *Manager {
	return &Manager{Run: run, Restic: ExecRestic, SSH: ExecSSH, Server: DefaultMediaServer(), Askpass: defaultAskpass, Snapshots: s, Notices: n, Dir: snapshots.DefaultDir, RunDir: DefaultRunDir,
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

// Locks: a place for copies is used by one at a time (so nobody unmounts
// another's disk, and a restore from one place goes beside a copy to another),
// copying is one job at a time, and the settings change under their own lock.
const (
	lockQueue   = "queue"
	lockTargets = "targets"
)

func (m *Manager) flock(ctx context.Context, name string, wait time.Duration, f func() error) error {
	return snapshots.Flock(ctx, filepath.Join(m.RunDir, "lock-"+name), wait, f)
}

// locked runs f as the only one at the place of target id, or ErrBusy.
func (m *Manager) locked(ctx context.Context, id string, f func() error) error {
	held := false
	err := m.flock(ctx, id, 0, func() error { held = true; return f() })
	if !held && errors.Is(err, ErrBusy) {
		return fmt.Errorf("%w: a backup or a restore is running", ErrBusy)
	}
	return err
}

// queued runs f when its turn comes: copies go one after another. While a
// restore reads from this very place, the others pass.
func (m *Manager) queued(ctx context.Context, id string, f func() error) error {
	for {
		held := false
		err := m.flock(ctx, lockQueue, snapshots.Forever, func() error {
			return m.flock(ctx, id, 0, func() error { held = true; return f() })
		})
		if held || !errors.Is(err, ErrBusy) {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(5 * time.Second):
		}
	}
}

// dropLock removes the lock file of a place that will not be used again.
func (m *Manager) dropLock(id string) { _ = os.Remove(filepath.Join(m.RunDir, "lock-"+id)) }

// edit the settings of target id; the page and a job may do it at once.
func (m *Manager) edit(id string, f func(t *Target) error) (t Target, err error) {
	return t, m.flock(context.Background(), lockTargets, 10*time.Second, func() error {
		if t, err = m.Target(id); err != nil {
			return err
		}
		if err := f(&t); err != nil {
			return err
		}
		return m.saveTarget(t)
	})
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

// alive: the disk mounted at is there and takes a write. A disk that is gone
// answers with anything: "no space left", "input/output error", or from the
// cache as if nothing had happened.
func (m *Manager) alive(at, uuid string) bool {
	if !m.present(uuid) {
		return false
	}
	name := filepath.Join(at, ".kinolune-probe")
	_ = os.Remove(name)
	f, err := os.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err == nil {
		_, err = f.WriteString("x")
		if err == nil {
			err = f.Sync()
		}
		f.Close()
		_ = os.Remove(name)
	}
	if errors.Is(err, syscall.ENOSPC) || errors.Is(err, syscall.EDQUOT) {
		// Believed only when it really is full.
		var s syscall.Statfs_t
		return syscall.Statfs(at, &s) == nil && s.Bavail <= max(s.Blocks/20, 64<<20/uint64(max(s.Bsize, 1)))
	}
	return err == nil
}

// guarded runs f on the disk mounted at and stops it when the disk goes:
// restic itself would go on trying for a quarter of an hour, and then blame
// the space or the data.
func (m *Manager) guarded(ctx context.Context, at, uuid string, f func(ctx context.Context) error) error {
	every := m.Watch
	if every <= 0 {
		every = 15 * time.Second
	}
	run, stop := context.WithCancel(ctx)
	defer stop()
	gone, ended := false, make(chan struct{})
	go func() {
		defer close(ended)
		for bad := 0; bad < 2; {
			select {
			case <-run.Done():
				return
			case <-time.After(every):
			}
			if m.alive(at, uuid) {
				bad = 0
			} else {
				bad++
			}
		}
		gone = true
		stop()
	}()
	err := f(run)
	stop()
	<-ended
	if err != nil && ctx.Err() == nil && (gone || !m.alive(at, uuid)) {
		return failed(FailDisk, "the disk went away or stopped answering: %w", err)
	}
	return err
}

// withDisk mounts the disk of t (systemd does it: this process has no access
// to disks) only for the time of f, whose context ends when the disk goes.
func (m *Manager) withDisk(ctx context.Context, t Target, f func(ctx context.Context) error) (err error) {
	if t.Kind != KindUSB {
		return f(ctx)
	}
	if !m.present(t.Disk) {
		return failed(FailDisk, "the disk is not connected")
	}
	// From here on it may not be unplugged.
	for _, o := range m.Targets() {
		if o.Disk == t.Disk {
			m.resolve("disk:" + o.ID)
		}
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
	return m.guarded(ctx, at, t.Disk, f)
}

// Scan lists the NAS folders with copies on the disk.
func (m *Manager) Scan(ctx context.Context, uuid string) ([]string, error) {
	if !uuidRE.MatchString(uuid) {
		return nil, invalid("choose a disk")
	}
	out := []string{}
	t := Target{ID: newID(), Spec: Spec{Kind: KindUSB, Disk: uuid, Folder: "x"}}
	err := m.locked(ctx, t.ID, func() error {
		defer m.dropLock(t.ID)
		if err := m.checkDisk(ctx, uuid); err != nil {
			return err
		}
		return m.withDisk(ctx, t, func(context.Context) error {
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
	if s.Kind == KindSFTP && s.Path == "" {
		s.Path = "kinolune/" + m.NASName()
	}
	t, err := m.prepare(ctx, s, sec)
	if err != nil {
		return View{}, "", err
	}
	recovery := newRecoveryKey()
	keyFile := m.file("keys", t.ID)
	err = m.locked(ctx, t.ID, func() error {
		return m.withDisk(ctx, t, func(ctx context.Context) error {
			if t.Warnings, err = m.probe(ctx, t, sec); err != nil {
				return err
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
	return m.view(t), recovery, nil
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
	err = m.locked(ctx, t.ID, func() error {
		return m.withDisk(ctx, t, func(ctx context.Context) error {
			if t.Warnings, err = m.probe(ctx, t, sec); err != nil {
				return err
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
	return m.view(t), nil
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
	if s.Kind == KindUSB {
		return t, m.checkDisk(ctx, s.Disk)
	}
	return t, sec.check(s.Kind)
}

// probe the place before the first use; the warnings are for the owner.
func (m *Manager) probe(ctx context.Context, t Target, sec Secret) ([]string, error) {
	switch t.Kind {
	case KindS3:
		return m.s3probe(ctx, t, sec)
	case KindSFTP:
		return m.sftpEnter(ctx, t, sec)
	}
	return nil, nil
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
	for _, f := range []string{m.file("targets", id+".json"), m.file("keys", id), m.file("secrets", id+".json"), m.file("state", id+".json"), m.file("ssh", "known-"+id)} {
		_ = os.Remove(f)
	}
	_ = os.RemoveAll(filepath.Join(m.Cache, id))
	_ = os.RemoveAll(m.mediaStage(id))
	m.dropLock(id)
}

// Confirm that the owner wrote the recovery key down: its last group. After
// that the key it replaces is removed, now or with the next copy.
func (m *Manager) Confirm(ctx context.Context, id, group string) error {
	typed := strings.NewReplacer("0", "O", "1", "I", "8", "B").Replace(strings.ToUpper(strings.TrimSpace(group)))
	t, err := m.edit(id, func(t *Target) error {
		tail := t.Tail
		if t.Pending != nil {
			tail = t.Pending.Tail
		} else if t.Confirmed {
			return nil
		}
		if tail == "" || typed != tail {
			return invalid("this is not the last group of the key")
		}
		if t.Pending != nil {
			t.retire(t.RecoveryID)
			t.RecoveryID, t.Pending = t.Pending.ID, nil
		}
		t.Confirmed, t.Tail = true, ""
		return nil
	})
	if err != nil {
		return err
	}
	m.resolve("key:" + id)
	if len(t.Retired) > 0 {
		ctx, cancel := context.WithTimeout(ctx, time.Minute)
		defer cancel()
		if err := m.locked(ctx, id, func() error {
			return m.open(ctx, t, func(ctx context.Context, env []string) error { return m.removeRetired(ctx, env, t) })
		}); err != nil {
			m.log().Warn("the old recovery key is removed with the next copy", "id", id, "err", err)
		}
	}
	return nil
}

func (t *Target) retire(key string) {
	if key != "" && !slices.Contains(t.Retired, key) {
		t.Retired = append(t.Retired, key)
	}
}

// removeRetired removes the replaced recovery keys from the repository.
func (m *Manager) removeRetired(ctx context.Context, env []string, t Target) error {
	ks, err := m.keys(ctx, env)
	if err != nil {
		return err
	}
	for _, old := range t.Retired {
		if old == t.RecoveryID {
			continue
		}
		if slices.ContainsFunc(ks, func(k resticKey) bool { return k.ID == old && !k.Current }) {
			if err := m.Restic(ctx, env, nil, "key", "remove", old); err != nil {
				return err
			}
		}
		if _, err := m.edit(t.ID, func(t *Target) error {
			t.Retired = slices.DeleteFunc(t.Retired, func(x string) bool { return x == old })
			return nil
		}); err != nil {
			return err
		}
	}
	return nil
}

// Change what is copied and when.
func (m *Manager) Change(id string, sources []string, every, at string, enabled bool) error {
	_, err := m.edit(id, func(t *Target) error {
		t.Sources, t.Every, t.At, t.Enabled = sources, every, at, enabled
		return t.Check()
	})
	return err
}

// ForgetPool takes the folders of a pool that goes away out of every backup:
// a missing one would stop the copies of all the others. It returns them by
// target for RememberPool. A backup with nothing else in it is switched off.
func (m *Manager) ForgetPool(ctx context.Context, pool string) (map[string][]string, error) {
	gone := map[string][]string{}
	of := func(s string) bool { return strings.HasPrefix(s, pool+"/") }
	for _, t := range m.Targets() {
		if !slices.ContainsFunc(t.Sources, of) {
			continue
		}
		if err := m.locked(ctx, t.ID, func() error {
			_, err := m.edit(t.ID, func(t *Target) error {
				var left []string
				for _, s := range t.Sources {
					if of(s) {
						gone[t.ID] = append(gone[t.ID], s)
					} else {
						left = append(left, s)
					}
				}
				if len(left) == 0 {
					if !t.Enabled {
						delete(gone, t.ID) // it stays off when the pool is back
					}
					t.Enabled = false
					return nil
				}
				t.Sources = left
				return nil
			})
			return err
		}); err != nil {
			return gone, err
		}
	}
	return gone, nil
}

// RememberPool puts folders of a pool that is back into the backups again.
func (m *Manager) RememberPool(pool string, sources map[string][]string) {
	for id, src := range sources {
		if _, err := m.edit(id, func(t *Target) error {
			before := len(t.Sources)
			for _, s := range src {
				if !slices.Contains(t.Sources, s) {
					t.Sources = append(t.Sources, s)
				}
			}
			if len(t.Sources) == before {
				t.Enabled = true // it had nothing else and was switched off
			}
			return t.Check()
		}); err != nil {
			m.log().Warn("the pool is not back in a backup", "pool", pool, "backup", id, "err", err)
		}
	}
}

// Delete the target here. The copies stay where they are.
func (m *Manager) Delete(ctx context.Context, id string) error {
	if _, err := m.Target(id); err != nil {
		return err
	}
	return m.locked(ctx, id, func() error {
		// A snapshot left by a job that was cut off would hold its data for ever.
		if err := m.sweepBackup(ctx, id); err != nil {
			return err
		}
		m.forgetTarget(id)
		for _, k := range []string{"backup:", "stale:", "check:", "disk:", "key:"} {
			m.resolve(k + id)
		}
		return nil
	})
}

// open runs f with the repository of t at hand.
func (m *Manager) open(ctx context.Context, t Target, f func(ctx context.Context, env []string) error) error {
	sec, err := m.secret(t)
	if err != nil {
		return err
	}
	switch t.Kind {
	case KindS3:
		err = m.s3reach(ctx, t, sec)
	case KindSFTP:
		err = m.sftpReach(ctx, t)
	}
	if err != nil {
		return err
	}
	return m.withDisk(ctx, t, func(ctx context.Context) error {
		env, err := m.env(ctx, t, sec, m.file("keys", t.ID))
		if err != nil {
			return err
		}
		return f(ctx, env)
	})
}

// Renew the recovery key: the old one stops working when the owner confirms
// the new one, and copying goes on meanwhile. This helps when it is lost, not
// when it is stolen: the data key of the repository stays.
func (m *Manager) Renew(ctx context.Context, id string) (string, error) {
	t, err := m.Target(id)
	if err != nil {
		return "", err
	}
	key, given := newRecoveryKey(), false
	err = m.locked(ctx, id, func() error {
		return m.open(ctx, t, func(ctx context.Context, env []string) error {
			fresh, err := m.addKey(ctx, env, key)
			if err != nil {
				return err
			}
			tail := key[len(key)-groupLen:]
			if _, err := m.edit(id, func(t *Target) error {
				if !t.Confirmed {
					t.retire(t.RecoveryID)
					t.RecoveryID, t.Tail = fresh, tail
					return nil
				}
				if t.Pending != nil {
					t.retire(t.Pending.ID)
				}
				t.Pending = &PendingKey{ID: fresh, Tail: tail, Since: m.now().UTC().Truncate(time.Second)}
				return nil
			}); err != nil {
				// Nobody would know what this key is for.
				return errors.Join(err, m.Restic(context.WithoutCancel(ctx), env, nil, "key", "remove", fresh))
			}
			given = true
			return nil
		})
	})
	if given {
		if err != nil {
			m.log().Warn("after the new recovery key", "id", id, "err", err)
		}
		return key, nil
	}
	return "", err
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
	err = m.locked(ctx, id, func() error {
		return m.open(ctx, t, func(ctx context.Context, env []string) error {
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
	if m.Server.exists() {
		out = append(out, SourceServer)
	}
	for _, s := range m.Snapshots.List() {
		if s.Pool != snapshots.SystemPool { // SourceUsers
			out = append(out, s.Pool+"/"+s.Subvolume)
		}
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
	// Asked for by the owner, who has seen the notice if the date is in doubt.
	if err := m.Snapshots.AcceptClock(); err != nil {
		return err
	}
	_, err = m.run(ctx, "systemctl", "start", "--no-block", jobUnit(id))
	return err
}

func jobUnit(id string) string     { return "alpha-backup@" + id + ".service" }
func restoreUnit(id string) string { return "alpha-restore@" + id + ".service" }

func (m *Manager) stopFile(id string) string { return filepath.Join(m.RunDir, "stop-"+id) }

// Stop the job of a target, running or waiting for its turn. The next try is
// as after a failure, in three hours; what was sent is not sent again.
func (m *Manager) Stop(ctx context.Context, id string) error {
	if _, err := m.Target(id); err != nil {
		return err
	}
	if err := writeSecret(m.stopFile(id), []byte("by the owner\n")); err != nil {
		return err
	}
	_, err := m.run(ctx, "systemctl", "stop", "--no-block", jobUnit(id))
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
	} else if r.Source == SourceServer {
		if !m.Server.exists() {
			return r, invalid("there is no media server here")
		}
		r.Pool, r.Subvolume = "", ""
	} else if !slices.Contains(m.Sources(), r.Pool+"/"+r.Subvolume) {
		return r, invalid("choose a pool to restore to")
	}
	r.ID, r.Name, r.State, r.Started = newID(), t.Name, "queued", m.now().UTC().Truncate(time.Second)
	if err := m.saveRestore(r); err != nil {
		return r, err
	}
	_, err = m.run(ctx, "systemctl", "start", "--no-block", restoreUnit(r.ID))
	return r, err
}

func names(ps []Person) string {
	var s []string
	for _, p := range ps {
		s = append(s, p.Name)
	}
	return strings.Join(s, ", ")
}
