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
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// DefaultDir holds the settings of snapshots and backups (root only).
const DefaultDir = "/var/lib/alpha/backup"

// Mass change: this share of the files' bytes gone or rewritten within a
// day stops the cleaning of the pool until an administrator looks at it.
// Every new version is compared, whatever the hour: an attack is followed by
// silence, and the version made right after it may be the last one for days.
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
	Run   storage.Runner
	Paths storage.Paths
	Dir   string
	// System: where the part of the system disk with the personal folders is
	// mounted, Users: where people see them ("": there are none).
	System, Users string
	// Disk: the filesystem beside the system that the installer made for
	// files (DIST-077); the personal folders go there. "": the system's own.
	Disk    string
	Notices Notices
	Log     *slog.Logger
	Now     func() time.Time
	// Usage of the filesystem at dir (nil: storage.Usage).
	Usage func(dir string) (size, free uint64, mounted bool)
	// Synced: the clock is set from the network (nil: ask timedated).
	Synced func() bool
}

// Settings is <Dir>/snapshots.json.
type Settings struct {
	// Policies by "<pool>/<subvolume>"; absent: DefaultPolicy.
	Policies map[string]Policy `json:"policies,omitempty"`
	// Paused pools: a mass change was seen, nothing is deleted.
	Paused map[string]Pause `json:"paused,omitempty"`
	// Accepted: when an administrator said the mass change of a pool was
	// theirs: later versions are compared with the newest one of then.
	Accepted map[string]time.Time `json:"accepted,omitempty"`
	// Compared: the newest version of "<pool>/<subvolume>" that was compared
	// with those before it.
	Compared map[string]string `json:"compared,omitempty"`
	// Looked: when a pool was found full of today's files; Stuck: folders
	// whose versions free less than their files say (space.go).
	Looked map[string]time.Time `json:"looked,omitempty"`
	Stuck  map[string]Stuck     `json:"stuck,omitempty"`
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

func (m *Manager) pool(name string) string {
	if name == SystemPool {
		return m.System
	}
	return filepath.Join(m.Paths.Pools, name)
}

// pools by name, the system disk last. Some may not be mounted.
func (m *Manager) pools() []string {
	var out []string
	for _, p := range storage.List(m.Paths) {
		out = append(out, p.Name)
	}
	if m.System != "" {
		out = append(out, SystemPool)
	}
	return out
}

// PathOf is the folder of snapshot id.
func (m *Manager) PathOf(pool, sv, id string) string {
	return filepath.Join(m.pool(pool), "snapshots", sv, id)
}

// check validates names that come from a request.
func (m *Manager) check(pool, sv string) error {
	if pool != SystemPool && storage.ValidName(pool) != nil || pool == SystemPool && m.System == "" || !slices.Contains(Of(pool), sv) {
		return fmt.Errorf("%w: unknown pool or subvolume", ErrInvalid)
	}
	if _, _, mounted := m.usage(m.pool(pool)); !mounted {
		return fmt.Errorf("%w: pool %q is not mounted", ErrNotFound, pool)
	}
	return nil
}

// writable: nothing is made or deleted in a pool that lacks a disk (BUG-421).
func (m *Manager) writable(pool string) error {
	if storage.ReadOnly(m.pool(pool)) {
		return fmt.Errorf("%w: pool %q lacks a disk and is open for reading only", ErrBusy, pool)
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

// Load reads the settings; a missing or damaged file gives the defaults.
func (m *Manager) Load() Settings {
	var s Settings
	if b, err := os.ReadFile(filepath.Join(m.Dir, "snapshots.json")); err == nil {
		if err := json.Unmarshal(b, &s); err != nil {
			m.log().Error("snapshots.json is damaged, using the defaults", "err", err)
			s = Settings{}
		}
	}
	fillMap(&s.Policies)
	fillMap(&s.Paused)
	fillMap(&s.Accepted)
	fillMap(&s.Compared)
	fillMap(&s.Looked)
	fillMap(&s.Stuck)
	return s
}

func fillMap[V any](m *map[string]V) {
	if *m == nil {
		*m = map[string]V{}
	}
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
	for _, pool := range m.pools() {
		if _, _, mounted := m.usage(m.pool(pool)); !mounted {
			continue
		}
		for _, sv := range Of(pool) {
			x := Subvolume{Pool: pool, Subvolume: sv, Policy: s.policy(pool, sv), Default: DefaultPolicy(sv), Snapshots: []Snapshot{}}
			if pa, ok := s.Paused[pool]; ok {
				x.Paused = &pa
			}
			for _, t := range m.times(pool, sv) {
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
	s.Accepted[pool] = m.now().UTC()
	if err := m.save(s); err != nil {
		return err
	}
	m.Notices.resolve("mass:" + pool)
	return nil
}

// ForgetPool drops the settings of a pool that was erased: a later one of the
// same name begins with the defaults.
func (m *Manager) ForgetPool(pool string) error {
	s := m.Load()
	delete(s.Paused, pool)
	delete(s.Accepted, pool)
	delete(s.Looked, pool)
	for _, sv := range Of(pool) {
		delete(s.Policies, pool+"/"+sv)
		delete(s.Compared, pool+"/"+sv)
		delete(s.Stuck, pool+"/"+sv)
	}
	return m.save(s)
}

func unitOf(path string) string {
	return strings.ReplaceAll(strings.Trim(path, "/"), "/", "-") + ".mount"
}

func exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func selinux() bool {
	_, err := os.Stat("/sys/fs/selinux/enforce")
	return err == nil
}

// Ensure makes the folders of snapshots in pool and mounts the media ones
// into the share; on a pool made before DIST-027 too.
func (m *Manager) Ensure(ctx context.Context, pool string) error {
	if pool == SystemPool {
		return os.MkdirAll(filepath.Join(m.pool(pool), "snapshots", UsersSubvolume), 0o755)
	}
	// Pools made before DIST-047 have no subvolume for the shared folders.
	if at := filepath.Join(m.pool(pool), samba.FoldersDir); !exists(at) {
		if _, err := m.run(ctx, "btrfs", "subvolume", "create", at); err != nil {
			return err
		}
		if selinux() {
			if _, err := m.run(ctx, "chcon", "-h", "system_u:object_r:samba_share_t:s0", at); err != nil {
				return err
			}
		}
	}
	base := filepath.Join(m.pool(pool), "snapshots")
	for _, sv := range Subvolumes {
		if err := os.MkdirAll(filepath.Join(base, sv), 0o755); err != nil {
			return err
		}
	}
	if selinux() {
		// Samba reads them; the snapshots carry the labels of their files.
		if _, err := m.run(ctx, "chcon", "-h", "system_u:object_r:samba_share_t:s0", base, filepath.Join(base, "media"), filepath.Join(base, samba.FoldersDir)); err != nil {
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
Options=bind,ro,x-systemd.device-bound=false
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
	if err := m.writable(pool); err != nil {
		return "", err
	}
	return m.create(ctx, pool, sv, filepath.Join(m.pool(pool), sv), force)
}

// create a version of sv from the subvolume at live.
func (m *Manager) create(ctx context.Context, pool, sv, live string, force bool) (string, error) {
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
	id := m.freeID(pool, sv, m.now().UTC(), time.Second)
	if _, err := m.run(ctx, "btrfs", "subvolume", "snapshot", "-r", live, m.PathOf(pool, sv, id)); err != nil {
		return "", err
	}
	m.log().Info("snapshot made", "pool", pool, "subvolume", sv, "id", id)
	return id, nil
}

// freeID: the first free name from t on, step by step.
func (m *Manager) freeID(pool, sv string, t time.Time, step time.Duration) string {
	for {
		id := t.Format(Layout)
		if _, err := os.Lstat(m.PathOf(pool, sv, id)); err != nil {
			return id
		}
		t = t.Add(step)
	}
}

// fromFuture renames the versions a wrong clock dated later than now to just
// before now. Left alone, such a version would be the newest one and
// protected until its date, and a daily folder would get one every hour.
func (m *Manager) fromFuture(pool, sv string) error {
	now := m.now().UTC()
	for _, t := range m.times(pool, sv) { // the newest first
		if !t.After(now.Add(time.Minute)) {
			break
		}
		to := m.freeID(pool, sv, now.Add(-time.Second), -time.Second)
		if err := os.Rename(m.PathOf(pool, sv, t.Format(Layout)), m.PathOf(pool, sv, to)); err != nil {
			return err
		}
		m.log().Warn("a version from the future is renamed", "pool", pool, "subvolume", sv, "id", t.Format(Layout), "to", to)
	}
	return nil
}

// Delete a snapshot. Its space is free some time later (settle).
func (m *Manager) Delete(ctx context.Context, pool, sv, id string) error {
	if err := m.checkID(pool, sv, id); err != nil {
		return err
	}
	if err := m.writable(pool); err != nil {
		return err
	}
	if _, err := m.run(ctx, "btrfs", "subvolume", "delete", m.PathOf(pool, sv, id)); err != nil {
		return err
	}
	m.log().Info("snapshot deleted", "pool", pool, "subvolume", sv, "id", id)
	return nil
}

// settle waits until the space of deleted versions is counted as free: after
// `subvolume sync` alone statfs still showed nothing free, and a loop that
// trusted it would delete every snapshot.
func (m *Manager) settle(ctx context.Context, pool string) {
	// Committed first: the cleaner starts now, not at the next commit (30 s).
	_, _ = m.run(ctx, "btrfs", "filesystem", "sync", m.pool(pool))
	_, _ = m.run(ctx, "btrfs", "subvolume", "sync", m.pool(pool))
	_, _ = m.run(ctx, "btrfs", "filesystem", "sync", m.pool(pool))
}

// Tick is the hourly run (alpha-snapshots.timer): the snapshots that are
// due, then the cleaning. One pool's trouble does not stop the others. It
// takes the lock itself, for one change at a time and never while it only
// reads files: a request of the page would wait for a walk over the pool.
func (m *Manager) Tick(ctx context.Context) error {
	trusted := m.ClockOK(ctx)
	errs := []error{Flock(ctx, m.lockFile(), Forever, func() error { return m.mend(ctx) })}
	for _, pool := range m.pools() {
		if _, _, mounted := m.usage(m.pool(pool)); !mounted || m.writable(pool) != nil {
			continue
		}
		key := "snapshot:" + pool
		if err := m.tickPool(ctx, pool, trusted); err != nil {
			m.log().Error("snapshots", "pool", pool, "err", err)
			m.Notices.raise(notify.Notice{Key: key, Code: notify.CodeSnapshotFailed, Level: notify.Critical,
				Params: map[string]string{"pool": pool, "error": short(err)}})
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

func (m *Manager) tickPool(ctx context.Context, pool string, trusted bool) error {
	var errs []error
	err := Flock(ctx, m.lockFile(), Forever, func() error {
		if err := m.Ensure(ctx, pool); err != nil {
			errs = append(errs, err)
		}
		for _, sv := range Of(pool) {
			if trusted {
				if err := m.fromFuture(pool, sv); err != nil {
					errs = append(errs, err)
				}
			}
			// With a clock that is behind, versions of the future stay as they
			// are, and one more of now is no harm.
			var last time.Time
			for _, t := range m.times(pool, sv) {
				if !t.After(m.now().Add(time.Minute)) {
					last = t
					break
				}
			}
			if m.Load().policy(pool, sv).Due(last, m.now()) {
				if _, err := m.Create(ctx, pool, sv, false); err != nil {
					errs = append(errs, err)
				}
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	// Always before anything is deleted; if the look fails, nothing is.
	compared := true
	for _, sv := range Of(pool) {
		if err := m.compare(ctx, pool, sv); err != nil {
			errs = append(errs, err)
			compared = false
		}
	}
	live := false
	if _, paused := m.Load().Paused[pool]; !paused && compared && trusted {
		if live, err = m.clean(ctx, pool); err != nil {
			errs = append(errs, err)
		}
	}
	m.floor(pool, live)
	return errors.Join(errs...)
}

// compare the newest version with those before, once: a mass change stops
// the cleaning. Manual versions and those made before a restore count too.
func (m *Manager) compare(ctx context.Context, pool, sv string) error {
	k, s, ts := pool+"/"+sv, m.Load(), m.times(pool, sv)
	if _, paused := s.Paused[pool]; paused || len(ts) == 0 || s.Compared[k] == ts[0].Format(Layout) {
		return nil
	}
	accepted := s.Accepted[pool]
	if accepted.After(m.now()) {
		// Said under a clock that was ahead: until that date no version would
		// be compared with anything.
		accepted = time.Time{}
	}
	pa, hit, err := m.massChange(ctx, pool, sv, ts, accepted)
	if errors.Is(err, fs.ErrNotExist) {
		return nil // deleted by the administrator meanwhile: the next run looks again
	}
	if err != nil {
		return err
	}
	if err := m.change(ctx, func(s *Settings) {
		s.Compared[k] = ts[0].Format(Layout)
		if hit {
			s.Paused[pool] = pa
		}
	}); err != nil {
		return err
	}
	if hit {
		m.Notices.raise(notify.Notice{Key: "mass:" + pool, Code: notify.CodeMassChange, Level: notify.Critical,
			Params: map[string]string{"pool": pool, "subvolume": sv, "percent": strconv.Itoa(pa.Percent), "files": strconv.Itoa(pa.Files)}})
	}
	return nil
}

func (m *Manager) pruned(pool string, n int) {
	if n > 0 {
		m.Notices.raise(notify.Notice{Key: "pruned:" + pool, Code: notify.CodeSnapshotsPruned, Level: notify.Warning,
			Params: map[string]string{"pool": pool, "count": strconv.Itoa(n)}})
	}
}

// floor: the pool is filling up and there is nothing to free automatically:
// only protected versions are left (or the cleaning is paused), and writing
// will be refused rather than versions lost; or (live) it is the files of
// today that fill it and deleting versions would not help.
func (m *Manager) floor(pool string, live bool) {
	key, s := "floor:"+pool, m.Load()
	size, free, _ := m.usage(m.pool(pool))
	held, spare := 0, 0
	for _, sv := range Of(pool) {
		held += len(m.times(pool, sv))
		spare += len(m.spare(pool, sv, s))
	}
	_, paused := s.Paused[pool]
	n := notify.Notice{Key: key, Code: notify.CodeSnapshotsFloor, Level: notify.Critical,
		Params: map[string]string{"pool": pool, "percent": strconv.Itoa(int(used(size, free) * 100))}}
	switch {
	case used(size, free) <= High || held == 0 || !paused && spare > 0 && !live:
		m.Notices.resolve(key)
		return
	case !paused && spare > 0:
		n.Code, n.Level = notify.CodePoolFullOfFiles, notify.Warning
	}
	m.Notices.raise(n)
}

// massChange compares the newest of ts with the one a day before (or the
// oldest, when all are younger): the share of the old bytes whose files are
// gone or rewritten. By inode, which snapshots keep: a renamed folder is no
// loss, files encrypted under new names are.
func (m *Manager) massChange(ctx context.Context, pool, sv string, ts []time.Time, accepted time.Time) (Pause, bool, error) {
	// Nothing before the newest version the administrator accepted.
	if i := slices.IndexFunc(ts, func(t time.Time) bool { return !t.After(accepted) }); i >= 0 {
		ts = ts[:i+1]
	}
	if len(ts) < 2 {
		return Pause{}, false, nil
	}
	old := ts[len(ts)-1]
	for _, t := range ts[1:] {
		if t.Before(ts[0].Add(-24*time.Hour + time.Minute)) {
			old = t
			break
		}
	}
	dir := m.PathOf(pool, sv, ts[0].Format(Layout))
	live := map[uint64]fileID{}
	if err := files(ctx, dir, func(i uint64, id fileID, _ int64) { live[i] = id }); err != nil {
		return Pause{}, false, err
	}
	var total, lost int64
	n := 0
	count := func(i uint64, id fileID, _ int64) {
		total += id.size
		if live[i] != id {
			lost += id.size
			n++
		}
	}
	before := m.PathOf(pool, sv, old.Format(Layout))
	var err error
	if sv != samba.FoldersDir {
		err = files(ctx, before, count)
	} else {
		// A whole shared folder goes only by an administrator's hand, moved or
		// removed: whoever writes into one cannot do that.
		var es []fs.DirEntry
		if es, err = os.ReadDir(before); err != nil {
			return Pause{}, false, err
		}
		for _, e := range es {
			if exists(filepath.Join(dir, e.Name())) {
				err = errors.Join(err, files(ctx, filepath.Join(before, e.Name()), count))
			}
		}
	}
	if err == nil {
		// Deleted while it was read: what was not seen is not lost.
		_, err = os.Lstat(dir)
	}
	if err != nil || total < massBytes || n < massFiles || float64(lost) < massShare*float64(total) {
		return Pause{}, false, err
	}
	return Pause{Since: m.now().UTC().Truncate(time.Second), Subvolume: sv, Percent: int(100 * lost / total), Files: n}, true, nil
}
