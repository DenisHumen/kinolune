// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// The previous versions of a shared folder go with it to another pool
// (DIST-072). A version is of all the folders of a pool, so the folder is put
// into the versions the new pool has, as it was then, and where there is none
// one is made of the version before it. They live by the rules of that pool.
//
// From the newest to the oldest: the files that are the same as in the version
// after it share its blocks.

// Carrying is what Carry needs to know.
type Carrying struct {
	Folder string // id of the shared folder
	// The folder FromDir of pool From; its version Last has the files of the
	// moment of the move.
	From, FromDir, Last string
	// The same files are in version Fresh of pool To, in the folder Dir.
	To, Dir, Fresh string
	// Before: versions from this one on are done ("": none).
	Before   string
	Progress func(n int64)
	// Done is told after each version.
	Done func(before string) error
}

// inodeCost is about what a file without blocks of its own takes in btrfs.
const inodeCost = 1 << 10

func (m *Manager) hasDir(pool string, t time.Time, dir string) bool {
	st, err := os.Lstat(filepath.Join(m.PathOf(pool, samba.FoldersDir, t.Format(Layout)), dir))
	return err == nil && st.IsDir()
}

// InVersions: some version of the shared folders of pool has dir.
func (m *Manager) InVersions(pool, dir string) bool {
	return slices.ContainsFunc(m.times(pool, samba.FoldersDir), func(t time.Time) bool {
		return exists(filepath.Join(m.PathOf(pool, samba.FoldersDir, t.Format(Layout)), dir))
	})
}

// CarryNeeds: bytes that the versions of dir take besides the files of today.
func (m *Manager) CarryNeeds(ctx context.Context, pool, dir string) (int64, error) {
	seen := map[uint64]fileID{}
	if err := files(ctx, filepath.Join(m.pool(pool), samba.FoldersDir, dir), func(i uint64, id fileID, _ int64) { seen[i] = id }); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return 0, err
	}
	var need int64
	for _, t := range m.times(pool, samba.FoldersDir) {
		err := files(ctx, filepath.Join(m.PathOf(pool, samba.FoldersDir, t.Format(Layout)), dir), func(i uint64, id fileID, _ int64) {
			need += inodeCost
			if seen[i] != id {
				seen[i] = id
				need += id.size
			}
		})
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return 0, err
		}
	}
	return need, nil
}

// CarryBegin makes a version on both pools while nobody writes in the folder:
// by them the files of the old versions are found again on the new pool. last
// is "" when the folder has no versions.
func (m *Manager) CarryBegin(ctx context.Context, from, fromDir, to string) (last, fresh string, err error) {
	if !slices.ContainsFunc(m.times(from, samba.FoldersDir), func(t time.Time) bool { return m.hasDir(from, t, fromDir) }) {
		return "", "", nil
	}
	err = Flock(ctx, m.lockFile(), time.Minute, func() error {
		if last, err = m.Create(ctx, from, samba.FoldersDir, true); err != nil {
			return err
		}
		// Not earlier than the last one: a small folder moves within a second,
		// and the version of the new pool would take the name of one to carry.
		after, err := time.Parse(Layout, last)
		if err != nil {
			return err
		}
		later := *m
		later.Now = func() time.Time {
			if now := m.now(); now.After(after) {
				return now
			}
			return after
		}
		fresh, err = later.Create(ctx, to, samba.FoldersDir, true)
		return err
	})
	return last, fresh, err
}

// carryTarget is a version of the new pool that gets the folder as it was in
// the version src of the old one.
type carryTarget struct {
	at, src time.Time
	made    bool // there is none of this time yet
}

// carryPlan: every version of the new pool that is younger than the oldest of
// the old one, and the old ones that have no neighbour in the same hour, as
// far as the rules of the pool keep them. Newest first.
func carryPlan(old, there []time.Time, p Policy, now time.Time) []carryTarget {
	source := func(t time.Time) (time.Time, bool) {
		i := slices.IndexFunc(old, func(o time.Time) bool { return !o.After(t) })
		if i < 0 {
			return time.Time{}, false
		}
		return old[i], true
	}
	var out []carryTarget
	for _, t := range there {
		if src, ok := source(t); ok {
			out = append(out, carryTarget{at: t, src: src})
		}
	}
	for _, o := range old {
		if !slices.ContainsFunc(there, func(t time.Time) bool { return !t.Before(o) && hour(t) == hour(o) }) {
			out = append(out, carryTarget{at: o, src: o, made: true})
		}
	}
	slices.SortFunc(out, func(a, b carryTarget) int { return b.at.Compare(a.at) })
	all := slices.Clone(there)
	for _, x := range out {
		if x.made {
			all = append(all, x.at)
		}
	}
	gone := p.Expired(all, now)
	return slices.DeleteFunc(out, func(x carryTarget) bool { return slices.ContainsFunc(gone, x.at.Equal) })
}

// carryTemp is where the version of a folder is put together: in the same
// folder as the versions, as a read-only one cannot change its parent.
func (m *Manager) carryTemp(pool, folder string) string {
	return m.PathOf(pool, samba.FoldersDir, ".moving-"+folder)
}

// CarryTidy removes what a cut off Carry left. busy: folders under way.
func (m *Manager) CarryTidy(ctx context.Context, pool string, busy func(folder string) bool) {
	es, _ := os.ReadDir(m.PathOf(pool, samba.FoldersDir, ""))
	for _, e := range es {
		if id, ok := strings.CutPrefix(e.Name(), ".moving-"); ok && !busy(id) {
			if _, err := m.run(ctx, "btrfs", "subvolume", "delete", m.carryTemp(pool, id)); err != nil {
				m.log().Warn("a half version stays", "pool", pool, "err", err)
			}
		}
	}
}

// Carry the versions. What it did stays done; given the last "before" it goes
// on from there.
func (m *Manager) Carry(ctx context.Context, c Carrying) error {
	sv := samba.FoldersDir
	last, err := time.Parse(Layout, c.Last)
	if err != nil {
		return err
	}
	fresh, err := time.Parse(Layout, c.Fresh)
	if err != nil {
		return err
	}
	// An attack before the move is found first; what comes now is no change
	// by anybody.
	if err := m.compare(ctx, c.To, sv); err != nil {
		return err
	}
	if err := m.change(ctx, func(s *Settings) {
		if s.Accepted[c.To].Before(fresh) {
			s.Accepted[c.To] = fresh
		}
	}); err != nil {
		return err
	}
	old := slices.DeleteFunc(m.times(c.From, sv), func(t time.Time) bool { return !t.Before(last) || !m.hasDir(c.From, t, c.FromDir) })
	before := fresh
	if c.Before != "" {
		if before, err = time.Parse(Layout, c.Before); err != nil {
			return err
		}
	}
	there := slices.DeleteFunc(m.times(c.To, sv), func(t time.Time) bool { return !t.Before(before) })
	// The version after: its files by their number on the old pool.
	prevSrc, prevAt := last, fresh
	if c.Before != "" {
		if i := slices.IndexFunc(old, func(o time.Time) bool { return !o.After(before) }); i >= 0 {
			prevSrc, prevAt = old[i], before
		}
		old = slices.DeleteFunc(old, func(t time.Time) bool { return !t.Before(before) })
	}
	known := m.filesOf(ctx, c, prevSrc)
	for _, x := range carryPlan(old, there, m.Load().policy(c.To, sv), m.now()) {
		if err := ctx.Err(); err != nil {
			return err
		}
		ok, err := m.carryOne(ctx, c, x, prevAt, known)
		if err != nil {
			return err
		}
		if ok {
			if x.src != prevSrc {
				known = m.filesOf(ctx, c, x.src)
			}
			prevSrc, prevAt = x.src, x.at
		}
		if err := c.Done(x.at.Format(Layout)); err != nil {
			return err
		}
	}
	return nil
}

type known struct {
	id   fileID
	path string
}

// filesOf a version of the old pool, by inode, which its versions share. What
// cannot be read is copied in full later.
func (m *Manager) filesOf(ctx context.Context, c Carrying, src time.Time) map[uint64]known {
	out := map[uint64]known{}
	top := filepath.Join(m.PathOf(c.From, samba.FoldersDir, src.Format(Layout)), c.FromDir)
	_ = filepath.WalkDir(top, func(p string, d fs.DirEntry, err error) error {
		if err != nil || ctx.Err() != nil || !d.Type().IsRegular() {
			return ctx.Err()
		}
		if fi, err := d.Info(); err == nil {
			if st, ok := fi.Sys().(*syscall.Stat_t); ok {
				rel, _ := filepath.Rel(top, p)
				out[st.Ino] = known{fileID{fi.Size(), fi.ModTime().UnixNano()}, rel}
			}
		}
		return nil
	})
	return out
}

// carryOne makes one version. ok is false when it is not needed any more: the
// hourly run has removed it, or the one it comes from.
func (m *Manager) carryOne(ctx context.Context, c Carrying, x carryTarget, next time.Time, by map[uint64]known) (ok bool, err error) {
	sv := samba.FoldersDir
	id := x.at.Format(Layout)
	tmp := m.carryTemp(c.To, c.Folder)
	drop := func(ctx context.Context) error {
		if !exists(tmp) {
			return nil
		}
		_, err := m.run(ctx, "btrfs", "subvolume", "delete", tmp)
		return err
	}
	if err := drop(ctx); err != nil {
		return false, err
	}
	defer func() {
		if !ok {
			err = errors.Join(err, drop(context.WithoutCancel(ctx)))
		}
	}()
	err = Flock(ctx, m.lockFile(), Forever, func() error {
		if err := m.writable(c.To); err != nil {
			return err
		}
		base := ""
		if ts := m.times(c.To, sv); x.made {
			if i := slices.IndexFunc(ts, func(t time.Time) bool { return !t.After(x.at) }); i >= 0 {
				base = m.PathOf(c.To, sv, ts[i].Format(Layout))
			}
		} else if base = m.PathOf(c.To, sv, id); !exists(base) {
			return fs.ErrNotExist
		}
		if base != "" {
			_, err := m.run(ctx, "btrfs", "subvolume", "snapshot", base, tmp)
			return err
		}
		if _, err := m.run(ctx, "btrfs", "subvolume", "create", tmp); err != nil || !selinux() {
			return err
		}
		_, err := m.run(ctx, "chcon", "-h", "system_u:object_r:samba_share_t:s0", tmp)
		return err
	})
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	err = func() error {
		from, err := os.OpenRoot(m.PathOf(c.From, sv, x.src.Format(Layout)))
		if err != nil {
			return err
		}
		defer from.Close()
		to, err := os.OpenRoot(tmp)
		if err != nil {
			return err
		}
		defer to.Close()
		// A version of the new pool made while the files were on their way has a
		// part of them. Dir was new to every version then, so it is nothing else.
		if err := to.RemoveAll(c.Dir); err != nil {
			return err
		}
		cp := &Copier{From: from, To: to, Progress: c.Progress}
		if twins, err := os.OpenRoot(m.PathOf(c.To, sv, next.Format(Layout))); err == nil {
			defer twins.Close()
			cp.Twins = twins
			cp.Twin = func(fi fs.FileInfo) string {
				if st, ok := fi.Sys().(*syscall.Stat_t); ok {
					if k, ok := by[st.Ino]; ok && k.id == (fileID{fi.Size(), fi.ModTime().UnixNano()}) {
						return path.Join(c.Dir, k.path)
					}
				}
				return ""
			}
		}
		return cp.Copy(ctx, c.FromDir, c.Dir)
	}()
	if errors.Is(err, fs.ErrNotExist) && !m.hasDir(c.From, x.src, c.FromDir) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if _, err := m.run(ctx, "btrfs", "property", "set", "-ts", tmp, "ro", "true"); err != nil {
		return false, err
	}
	if err := Flock(ctx, m.lockFile(), Forever, func() error {
		at := m.PathOf(c.To, sv, id)
		if x.made {
			if exists(at) {
				return fs.ErrNotExist // made meanwhile, by nobody we know
			}
			return os.Rename(tmp, at)
		}
		if !exists(at) {
			return fs.ErrNotExist
		}
		dir, err := os.OpenRoot(filepath.Dir(at))
		if err != nil {
			return err
		}
		defer dir.Close()
		return exchange(dir, filepath.Base(tmp), id)
	}); errors.Is(err, fs.ErrNotExist) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	// The version without the folder, after the exchange.
	if err := drop(ctx); err != nil {
		m.log().Warn("the version before stays until the next run", "pool", c.To, "id", id, "err", err)
	}
	return true, nil
}
