// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// DefaultDir holds the settings of snapshots and backups (root only).
const DefaultDir = "/var/lib/alpha/backup"

// Space: over High the oldest unprotected snapshots go, until under Low.
const (
	High = 0.85
	Low  = 0.80
)

// Mass change: this share of the files' bytes gone or rewritten within a
// day stops the cleaning of the pool until an administrator looks at it.
const (
	massShare = 0.20
	massFiles = 20
	massBytes = 100 << 20
)

// Errors of the operations.
var (
	ErrNotFound = errors.New("no such snapshot")
	ErrInvalid  = errors.New("invalid request")
	ErrBusy     = errors.New("busy")
)

// Notices raises and clears notices (nil functions: none).
type Notices struct {
	Raise   func(notify.Notice)
	Resolve func(key string)
}

func (n Notices) raise(x notify.Notice) {
	if n.Raise != nil {
		n.Raise(x)
	}
}

func (n Notices) resolve(key string) {
	if n.Resolve != nil {
		n.Resolve(key)
	}
}

// Manager works on the snapshots of the pools.
type Manager struct {
	Run     storage.Runner
	Paths   storage.Paths
	Dir     string
	Notices Notices
	Log     *slog.Logger
	Now     func() time.Time
	// Usage of the filesystem at dir (nil: storage.Usage).
	Usage func(dir string) (size, free uint64, mounted bool)
}

// Settings is <Dir>/snapshots.json.
type Settings struct {
	// Policies by "<pool>/<subvolume>"; absent: DefaultPolicy.
	Policies map[string]Policy `json:"policies,omitempty"`
	// Paused pools: a mass change was seen, nothing is deleted.
	Paused map[string]Pause `json:"paused,omitempty"`
	// Accepted: when an administrator said the mass change of a pool was
	// theirs; versions before that are not compared again.
	Accepted map[string]time.Time `json:"accepted,omitempty"`
}

// Pause is why the cleaning of a pool waits for an administrator.
type Pause struct {
	Since     time.Time `json:"since"`
	Subvolume string    `json:"subvolume"`
	Percent   int       `json:"percent"`
	Files     int       `json:"files"`
}

// Snapshot is one version of a subvolume.
type Snapshot struct {
	ID        string    `json:"id"`
	Time      time.Time `json:"time"`
	Protected bool      `json:"protected"`
}

// Subvolume with its snapshots, newest first.
type Subvolume struct {
	Pool      string     `json:"pool"`
	Subvolume string     `json:"subvolume"`
	Policy    Policy     `json:"policy"`
	Default   Policy     `json:"default_policy"`
	Paused    *Pause     `json:"paused,omitempty"`
	Snapshots []Snapshot `json:"snapshots"`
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

func (m *Manager) usage(dir string) (uint64, uint64, bool) {
	if m.Usage != nil {
		return m.Usage(dir)
	}
	return storage.Usage(dir)
}

func (m *Manager) run(ctx context.Context, name string, args ...string) (string, error) {
	return m.Run.Run(ctx, "", name, args...)
}

func (m *Manager) pool(name string) string { return filepath.Join(m.Paths.Pools, name) }

// PathOf is the folder of snapshot id.
func (m *Manager) PathOf(pool, sv, id string) string {
	return filepath.Join(m.pool(pool), "snapshots", sv, id)
}

// check validates names that come from a request.
func (m *Manager) check(pool, sv string) error {
	if storage.ValidName(pool) != nil || !slices.Contains(Subvolumes, sv) {
		return fmt.Errorf("%w: unknown pool or subvolume", ErrInvalid)
	}
	if _, _, mounted := m.usage(m.pool(pool)); !mounted {
		return fmt.Errorf("%w: pool %q is not mounted", ErrNotFound, pool)
	}
	return nil
}

func (m *Manager) checkID(pool, sv, id string) error {
	if err := m.check(pool, sv); err != nil {
		return err
	}
	if _, err := time.Parse(Layout, id); err != nil {
		return fmt.Errorf("%w: bad snapshot id", ErrInvalid)
	}
	if st, err := os.Lstat(m.PathOf(pool, sv, id)); err != nil || !st.IsDir() {
		return ErrNotFound
	}
	return nil
}

// Locked runs f as the only change to snapshots on this machine.
func (m *Manager) Locked(f func() error) error {
	if err := os.MkdirAll(m.Paths.Work, 0o700); err != nil {
		return err
	}
	lf, err := os.OpenFile(filepath.Join(m.Paths.Work, "snapshots.lock"), os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	defer lf.Close()
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	return f()
}

// Load reads the settings; a missing or damaged file gives the defaults.
func (m *Manager) Load() Settings {
	s := Settings{Policies: map[string]Policy{}, Paused: map[string]Pause{}}
	b, err := os.ReadFile(filepath.Join(m.Dir, "snapshots.json"))
	if err != nil {
		return s
	}
	if err := json.Unmarshal(b, &s); err != nil {
		m.log().Error("snapshots.json is damaged, using the defaults", "err", err)
		return Settings{Policies: map[string]Policy{}, Paused: map[string]Pause{}}
	}
	if s.Policies == nil {
		s.Policies = map[string]Policy{}
	}
	if s.Paused == nil {
		s.Paused = map[string]Pause{}
	}
	return s
}

func (m *Manager) save(s Settings) error {
	if err := os.MkdirAll(m.Dir, 0o700); err != nil {
		return err
	}
	b, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return samba.WriteAtomic(filepath.Join(m.Dir, "snapshots.json"), append(b, '\n'), 0o600)
}

func (s Settings) policy(pool, sv string) Policy {
	if p, ok := s.Policies[pool+"/"+sv]; ok && p.Check() == nil {
		return p
	}
	return DefaultPolicy(sv)
}

func (m *Manager) times(pool, sv string) []time.Time {
	es, _ := os.ReadDir(filepath.Join(m.pool(pool), "snapshots", sv))
	var out []time.Time
	for _, e := range es {
		if t, err := time.Parse(Layout, e.Name()); err == nil && e.IsDir() {
			out = append(out, t)
		}
	}
	slices.SortFunc(out, func(a, b time.Time) int { return b.Compare(a) })
	return out
}

// List every subvolume of the mounted pools.
func (m *Manager) List() []Subvolume {
	s, now := m.Load(), m.now()
	out := []Subvolume{}
	for _, p := range storage.List(m.Paths) {
		if _, _, mounted := m.usage(m.pool(p.Name)); !mounted {
			continue
		}
		for _, sv := range Subvolumes {
			x := Subvolume{Pool: p.Name, Subvolume: sv, Policy: s.policy(p.Name, sv), Default: DefaultPolicy(sv), Snapshots: []Snapshot{}}
			if pa, ok := s.Paused[p.Name]; ok {
				x.Paused = &pa
			}
			for _, t := range m.times(p.Name, sv) {
				x.Snapshots = append(x.Snapshots, Snapshot{ID: t.Format(Layout), Time: t, Protected: x.Policy.Protected(t, now)})
			}
			out = append(out, x)
		}
	}
	return out
}

// SetPolicy of a subvolume.
func (m *Manager) SetPolicy(pool, sv string, p Policy) error {
	if err := m.check(pool, sv); err != nil {
		return err
	}
	if err := p.Check(); err != nil {
		return fmt.Errorf("%w: %v", ErrInvalid, err)
	}
	s := m.Load()
	s.Policies[pool+"/"+sv] = p
	return m.save(s)
}

// Resume the cleaning of a pool stopped by a mass change.
func (m *Manager) Resume(pool string) error {
	s := m.Load()
	delete(s.Paused, pool)
	if s.Accepted == nil {
		s.Accepted = map[string]time.Time{}
	}
	s.Accepted[pool] = m.now().UTC()
	if err := m.save(s); err != nil {
		return err
	}
	m.Notices.resolve("mass:" + pool)
	return nil
}

func unitOf(path string) string {
	return strings.ReplaceAll(strings.Trim(path, "/"), "/", "-") + ".mount"
}

func selinux() bool {
	_, err := os.Stat("/sys/fs/selinux/enforce")
	return err == nil
}

// Ensure makes the folders of snapshots in pool and mounts the media ones
// into the share; on a pool made before DIST-027 too.
func (m *Manager) Ensure(ctx context.Context, pool string) error {
	base := filepath.Join(m.pool(pool), "snapshots")
	for _, sv := range Subvolumes {
		if err := os.MkdirAll(filepath.Join(base, sv), 0o755); err != nil {
			return err
		}
	}
	if selinux() {
		// Samba reads them; the snapshots carry the labels of their files.
		if _, err := m.run(ctx, "chcon", "-h", "system_u:object_r:samba_share_t:s0", base, filepath.Join(base, "media")); err != nil {
			return err
		}
	}
	media := filepath.Join(m.Paths.Media, pool)
	if _, _, mounted := m.usage(media); !mounted {
		return nil // the next run
	}
	at := filepath.Join(media, ".snapshots")
	unit := filepath.Join(m.Paths.Units, unitOf(at))
	text := fmt.Sprintf(`# Made by the Kinolune admin (DIST-027).
[Unit]
Description=Kinolune pool %s: previous versions
Requires=%s
After=%s

[Mount]
What=%s
Where=%s
Type=none
Options=bind,ro
TimeoutSec=30

[Install]
WantedBy=multi-user.target %s
`, pool, unitOf(media)+" "+unitOf(m.pool(pool)), unitOf(media)+" "+unitOf(m.pool(pool)), filepath.Join(base, "media"), at, unitOf(media))
	old, _ := os.ReadFile(unit)
	_, _, mounted := m.usage(at)
	if string(old) == text && mounted {
		return nil
	}
	if !mounted {
		// The folder is in the shared subvolume: anything but a folder there
		// was planted, a mount would follow a link.
		if st, err := os.Lstat(at); err == nil && !st.IsDir() {
			if err := os.Remove(at); err != nil {
				return err
			}
		}
		if err := os.Mkdir(at, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
			return err
		}
	}
	if string(old) != text {
		if err := samba.WriteAtomic(unit, []byte(text), 0o644); err != nil {
			return err
		}
		if _, err := m.run(ctx, "systemctl", "daemon-reload"); err != nil {
			return err
		}
	}
	_, err := m.run(ctx, "systemctl", "enable", "--now", unitOf(at))
	return err
}

var generationRE = regexp.MustCompile(`(?m)^\s*Generation:\s+(\d+)`)

func (m *Manager) generation(ctx context.Context, path string) (uint64, error) {
	out, err := m.run(ctx, "btrfs", "subvolume", "show", path)
	if err != nil {
		return 0, err
	}
	g := generationRE.FindStringSubmatch(out)
	if g == nil {
		return 0, fmt.Errorf("no generation of %s", path)
	}
	return strconv.ParseUint(g[1], 10, 64)
}

// Create a snapshot now. Without force nothing is made (id "") when the
// subvolume has not changed since the newest one.
func (m *Manager) Create(ctx context.Context, pool, sv string, force bool) (string, error) {
	if err := m.check(pool, sv); err != nil {
		return "", err
	}
	live := filepath.Join(m.pool(pool), sv)
	// What clients have written so far belongs to the version.
	if _, err := m.run(ctx, "btrfs", "filesystem", "sync", m.pool(pool)); err != nil {
		return "", err
	}
	if ts := m.times(pool, sv); len(ts) > 0 && !force {
		a, err1 := m.generation(ctx, live)
		b, err2 := m.generation(ctx, m.PathOf(pool, sv, ts[0].Format(Layout)))
		if err1 == nil && err2 == nil && a <= b {
			return "", nil
		}
	}
	if err := os.MkdirAll(filepath.Join(m.pool(pool), "snapshots", sv), 0o755); err != nil {
		return "", err
	}
	t := m.now().UTC()
	for {
		if _, err := os.Lstat(m.PathOf(pool, sv, t.Format(Layout))); err != nil {
			break
		}
		t = t.Add(time.Second)
	}
	id := t.Format(Layout)
	if _, err := m.run(ctx, "btrfs", "subvolume", "snapshot", "-r", live, m.PathOf(pool, sv, id)); err != nil {
		return "", err
	}
	m.log().Info("snapshot made", "pool", pool, "subvolume", sv, "id", id)
	return id, nil
}

// Delete a snapshot and wait until its space is counted as free: after
// `subvolume sync` alone statfs still showed nothing free, and a loop that
// trusted it would delete every snapshot.
func (m *Manager) Delete(ctx context.Context, pool, sv, id string) error {
	if err := m.checkID(pool, sv, id); err != nil {
		return err
	}
	if _, err := m.run(ctx, "btrfs", "subvolume", "delete", m.PathOf(pool, sv, id)); err != nil {
		return err
	}
	m.log().Info("snapshot deleted", "pool", pool, "subvolume", sv, "id", id)
	m.settle(ctx, pool)
	return nil
}

func (m *Manager) settle(ctx context.Context, pool string) {
	// Committed first: the cleaner starts now, not at the next commit (30 s).
	_, _ = m.run(ctx, "btrfs", "filesystem", "sync", m.pool(pool))
	_, _ = m.run(ctx, "btrfs", "subvolume", "sync", m.pool(pool))
	_, _ = m.run(ctx, "btrfs", "filesystem", "sync", m.pool(pool))
}

// Tick is the hourly run (alpha-snapshots.timer): the snapshots that are
// due, then the cleaning. One pool's trouble does not stop the others.
func (m *Manager) Tick(ctx context.Context) error {
	var errs []error
	for _, p := range storage.List(m.Paths) {
		if _, _, mounted := m.usage(m.pool(p.Name)); !mounted {
			continue
		}
		key := "snapshot:" + p.Name
		if err := m.tickPool(ctx, p.Name); err != nil {
			m.log().Error("snapshots", "pool", p.Name, "err", err)
			m.Notices.raise(notify.Notice{Key: key, Code: notify.CodeSnapshotFailed, Level: notify.Critical,
				Params: map[string]string{"pool": p.Name, "error": short(err)}})
			errs = append(errs, err)
			continue
		}
		m.Notices.resolve(key)
	}
	return errors.Join(errs...)
}

func short(err error) string {
	s := strings.Join(strings.Fields(err.Error()), " ")
	if r := []rune(s); len(r) > 200 {
		s = string(r[:200]) + "…"
	}
	return s
}

func (m *Manager) tickPool(ctx context.Context, pool string) error {
	var errs []error
	if err := m.Ensure(ctx, pool); err != nil {
		errs = append(errs, err)
	}
	s, now := m.Load(), m.now()
	size, free, _ := m.usage(m.pool(pool))
	tight := used(size, free) > High
	for _, sv := range Subvolumes {
		pol := s.policy(pool, sv)
		var last time.Time
		if ts := m.times(pool, sv); len(ts) > 0 {
			last = ts[0]
		}
		id := ""
		if pol.Due(last, now) {
			var err error
			if id, err = m.Create(ctx, pool, sv, false); err != nil {
				errs = append(errs, err)
				continue
			}
		}
		if _, paused := s.Paused[pool]; paused {
			continue
		}
		// A walk over all files: with a new version four times a day, and
		// always before something is deleted for want of space.
		if tight || id != "" && (pol.Hourly == 0 || now.Hour()%6 == 0) {
			if pa, ok := m.massChange(ctx, pool, sv, s.Accepted[pool]); ok {
				s.Paused[pool] = pa
				if err := m.save(s); err != nil {
					errs = append(errs, err)
				}
				m.Notices.raise(notify.Notice{Key: "mass:" + pool, Code: notify.CodeMassChange, Level: notify.Critical,
					Params: map[string]string{"pool": pool, "subvolume": sv, "percent": strconv.Itoa(pa.Percent), "files": strconv.Itoa(pa.Files)}})
			}
		}
	}
	if _, paused := s.Paused[pool]; !paused {
		if err := m.clean(ctx, pool, s); err != nil {
			errs = append(errs, err)
		}
	}
	m.floor(pool, s)
	return errors.Join(errs...)
}

func used(size, free uint64) float64 {
	if size == 0 {
		return 0
	}
	return 1 - float64(free)/float64(size)
}

type cand struct {
	sv string
	t  time.Time
}

// spare: the snapshots that may go for want of space, oldest first: not in
// the protected days and never the newest of a subvolume.
func (m *Manager) spare(pool string, s Settings) []cand {
	var out []cand
	for _, sv := range Subvolumes {
		pol := s.policy(pool, sv)
		for i, t := range m.times(pool, sv) {
			if i > 0 && !pol.Protected(t, m.now()) {
				out = append(out, cand{sv, t})
			}
		}
	}
	slices.SortFunc(out, func(a, b cand) int { return a.t.Compare(b.t) })
	return out
}

func (m *Manager) clean(ctx context.Context, pool string, s Settings) error {
	for _, sv := range Subvolumes {
		for _, t := range s.policy(pool, sv).Expired(m.times(pool, sv), m.now()) {
			if err := m.Delete(ctx, pool, sv, t.Format(Layout)); err != nil {
				return err
			}
		}
	}
	size, free, _ := m.usage(m.pool(pool))
	if used(size, free) <= High {
		return nil
	}
	n := 0
	for _, c := range m.spare(pool, s) {
		if used(size, free) < Low {
			break
		}
		if err := m.Delete(ctx, pool, c.sv, c.t.Format(Layout)); err != nil {
			return err
		}
		n++
		size, free, _ = m.usage(m.pool(pool))
	}
	if n > 0 {
		m.Notices.raise(notify.Notice{Key: "pruned:" + pool, Code: notify.CodeSnapshotsPruned, Level: notify.Warning,
			Params: map[string]string{"pool": pool, "count": strconv.Itoa(n)}})
	}
	return nil
}

// floor: the pool is filling up and only protected snapshots are left (or
// the cleaning is paused): writing will be refused rather than versions lost.
func (m *Manager) floor(pool string, s Settings) {
	key := "floor:" + pool
	size, free, _ := m.usage(m.pool(pool))
	held := 0
	for _, sv := range Subvolumes {
		held += len(m.times(pool, sv))
	}
	_, paused := s.Paused[pool]
	if u := used(size, free); u > High && held > 0 && (paused || len(m.spare(pool, s)) == 0) {
		m.Notices.raise(notify.Notice{Key: key, Code: notify.CodeSnapshotsFloor, Level: notify.Critical,
			Params: map[string]string{"pool": pool, "percent": strconv.Itoa(int(u * 100))}})
		return
	}
	m.Notices.resolve(key)
}

type fileID struct {
	size  int64
	mtime int64
}

func files(ctx context.Context, dir string, each func(ino uint64, id fileID)) error {
	return filepath.WalkDir(dir, func(_ string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil || !d.Type().IsRegular() {
			return nil
		}
		if fi, err := d.Info(); err == nil {
			if st, ok := fi.Sys().(*syscall.Stat_t); ok {
				each(st.Ino, fileID{fi.Size(), fi.ModTime().UnixNano()})
			}
		}
		return nil
	})
}

// massChange compares the newest version with the one a day before (or the
// oldest, when all are younger): the share of the old bytes whose files are
// gone or rewritten. By inode, which snapshots keep: a renamed folder is no
// loss, files encrypted under new names are.
func (m *Manager) massChange(ctx context.Context, pool, sv string, accepted time.Time) (Pause, bool) {
	ts := slices.DeleteFunc(m.times(pool, sv), func(t time.Time) bool { return t.Before(accepted) })
	if len(ts) < 2 {
		return Pause{}, false
	}
	old := ts[len(ts)-1]
	for _, t := range ts[1:] {
		if t.Before(ts[0].Add(-24*time.Hour + time.Minute)) {
			old = t
			break
		}
	}
	live := map[uint64]fileID{}
	if files(ctx, m.PathOf(pool, sv, ts[0].Format(Layout)), func(i uint64, id fileID) { live[i] = id }) != nil {
		return Pause{}, false
	}
	var total, lost int64
	n := 0
	err := files(ctx, m.PathOf(pool, sv, old.Format(Layout)), func(i uint64, id fileID) {
		total += id.size
		if live[i] != id {
			lost += id.size
			n++
		}
	})
	if err != nil || total < massBytes || n < massFiles || float64(lost) < massShare*float64(total) {
		return Pause{}, false
	}
	return Pause{Since: m.now().UTC().Truncate(time.Second), Subvolume: sv, Percent: int(100 * lost / total), Files: n}, true
}
