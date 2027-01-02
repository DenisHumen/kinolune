// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// maxEntries of a folder shown at once.
const maxEntries = 2000

// Entry of a folder in a snapshot.
type Entry struct {
	Name string    `json:"name"`
	Dir  bool      `json:"dir"`
	Size int64     `json:"size"`
	Time time.Time `json:"time"`
	// Now: how it compares with the pool today: same, changed, missing.
	Now string `json:"now"`
}

// Listing is one folder of a snapshot.
type Listing struct {
	Path      string  `json:"path"`
	Entries   []Entry `json:"entries"`
	Truncated bool    `json:"truncated,omitempty"`
}

// clean is a path inside a snapshot: relative, no "..", "." for its root.
func cleanPath(p string) (string, error) {
	if strings.ContainsRune(p, 0) || len(p) > 4096 {
		return "", fmt.Errorf("%w: bad path", ErrInvalid)
	}
	p = strings.TrimPrefix(path.Clean("/"+p), "/")
	if p == "" {
		p = "."
	}
	return p, nil
}

// roots opens a snapshot and the live subvolume.
func (m *Manager) roots(pool, sv, id string) (snap, live *os.Root, err error) {
	if err := m.checkID(pool, sv, id); err != nil {
		return nil, nil, err
	}
	if snap, err = os.OpenRoot(m.PathOf(pool, sv, id)); err != nil {
		return nil, nil, err
	}
	if live, err = os.OpenRoot(filepath.Join(m.pool(pool), sv)); err != nil {
		snap.Close()
		return nil, nil, err
	}
	return snap, live, nil
}

// Browse a folder of a snapshot, folders first.
func (m *Manager) Browse(pool, sv, id, dir string) (Listing, error) {
	dir, err := cleanPath(dir)
	if err != nil {
		return Listing{}, err
	}
	snap, live, err := m.roots(pool, sv, id)
	if err != nil {
		return Listing{}, err
	}
	defer snap.Close()
	defer live.Close()
	if fi, err := snap.Lstat(dir); err != nil || !fi.IsDir() {
		return Listing{}, ErrNotFound
	}
	names, err := readNames(snap, dir)
	if err != nil {
		return Listing{}, err
	}
	slices.Sort(names)
	out := Listing{Path: strings.TrimPrefix(dir, "."), Entries: []Entry{}}
	for _, n := range names {
		if dir == "." && n == ".snapshots" || strings.HasPrefix(n, tempPrefix) {
			continue
		}
		if len(out.Entries) == maxEntries {
			out.Truncated = true
			break
		}
		fi, err := snap.Lstat(path.Join(dir, n))
		if err != nil {
			continue
		}
		e := Entry{Name: n, Dir: fi.IsDir(), Size: fi.Size(), Time: fi.ModTime().UTC(), Now: "same"}
		if e.Dir {
			e.Size = 0
		}
		switch now, err := live.Lstat(path.Join(dir, n)); {
		case err != nil:
			e.Now = "missing"
		case now.IsDir() != e.Dir, !e.Dir && (now.Size() != fi.Size() || !now.ModTime().Equal(fi.ModTime())):
			e.Now = "changed"
		}
		out.Entries = append(out.Entries, e)
	}
	slices.SortStableFunc(out.Entries, func(a, b Entry) int {
		switch {
		case a.Dir == b.Dir:
			return 0
		case a.Dir:
			return -1
		}
		return 1
	})
	return out, nil
}

// Restore the file or folder p of a snapshot. If it is still there, the old
// version is put beside it as "name (2026-12-20 14-00).ext"; with replace it
// takes its place in one step, and the state before is a version made just
// before that step, when the copy is ready. What was written in between is
// put beside it (kept). Returns the path of what was restored.
func (m *Manager) Restore(ctx context.Context, pool, sv, id, p string, replace bool) (to, kept string, err error) {
	if p, err = cleanPath(p); err != nil {
		return "", "", err
	}
	if p == "." || p == ".snapshots" {
		return "", "", fmt.Errorf("%w: choose a file or a folder", ErrInvalid)
	}
	snap, live, err := m.roots(pool, sv, id)
	if err != nil {
		return "", "", err
	}
	if err := m.writable(pool); err != nil {
		snap.Close()
		live.Close()
		return "", "", err
	}
	defer snap.Close()
	defer live.Close()
	fi, err := snap.Lstat(p)
	if err != nil {
		return "", "", ErrNotFound
	}
	c := &Copier{From: snap, To: live}
	if err := parents(c, path.Dir(p)); err != nil {
		return "", "", err
	}
	// Written down first: a copy that is cut off would stay for ever.
	w := &pending{Kind: "file", Pool: pool, Sub: sv, Tmp: tempName(path.Dir(p)), Path: p}
	if err := m.begin(w); err != nil {
		return "", "", err
	}
	defer func() {
		// Also after a request that ran out of time: either the copy goes, or
		// what it replaced is put in order.
		k, e := m.settleFile(context.WithoutCancel(ctx), w)
		if e != nil {
			m.log().Error("the next hourly run ends this restore", "err", e)
		}
		kept = k
	}()
	if err := c.Copy(ctx, p, w.Tmp); err != nil {
		return "", "", err
	}
	exists := func(x string) bool { _, err := live.Lstat(x); return err == nil }
	if to = p; exists(p) && replace {
		is, err := live.Lstat(w.Tmp)
		if err != nil {
			return "", "", err
		}
		saved, err := m.Create(ctx, pool, sv, true)
		if err != nil {
			return "", "", fmt.Errorf("the state now was not saved, nothing changed: %w", err)
		}
		w.Fresh, w.Saved = inode(is), saved
		if err := m.note(w); err != nil {
			return "", "", err
		}
		if err := exchange(live, w.Tmp, p); err != nil {
			return "", "", err
		}
	} else {
		if exists(p) {
			t, _ := time.Parse(Layout, id)
			to = named(p, fi.IsDir(), "", t, exists)
		}
		if err := live.Rename(w.Tmp, to); err != nil {
			return "", "", err
		}
	}
	m.log().Info("restored from a snapshot", "pool", pool, "subvolume", sv, "id", id, "replace", replace)
	return to, "", nil
}

// parents makes the folders of dir that are gone, as they were.
func parents(c *Copier, dir string) error {
	if dir == "." {
		return nil
	}
	if err := parents(c, path.Dir(dir)); err != nil {
		return err
	}
	if fi, err := c.To.Stat(dir); err == nil {
		if !fi.IsDir() {
			return fmt.Errorf("%w: %s is a file now", ErrInvalid, dir)
		}
		return nil
	}
	if err := c.To.Mkdir(dir, 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return err
	}
	return c.Dress(dir, dir)
}

// services that hold the media folder open.
var services = []string{"smb.service", "alpha-media.service"}

// Rollback puts the whole subvolume back to snapshot id. The state now
// becomes a snapshot first (its id is returned), so nothing is lost.
func (m *Manager) Rollback(ctx context.Context, pool, sv, id string) (saved string, err error) {
	if err := m.checkID(pool, sv, id); err != nil {
		return "", err
	}
	if err := m.writable(pool); err != nil {
		return "", err
	}
	top := m.pool(pool)
	// The copy is made first and takes the place of the folder in one step:
	// a power cut never leaves the pool without it.
	w := &pending{Kind: "subvolume", Pool: pool, Sub: sv, Tmp: "." + sv + "-new-" + m.now().UTC().Format(Layout)}
	if err := m.begin(w); err != nil {
		return "", err
	}
	fresh := filepath.Join(top, w.Tmp)
	defer func() {
		if err != nil {
			if e := m.settleSubvolume(context.WithoutCancel(ctx), w); e != nil {
				m.log().Error("the next hourly run ends this restore", "err", e)
			}
		}
	}()
	if _, err := m.run(ctx, "btrfs", "subvolume", "snapshot", m.PathOf(pool, sv, id), fresh); err != nil {
		return "", err
	}
	if w.Fresh, err = m.uuid(ctx, fresh); err != nil {
		return "", err
	}
	if err := m.note(w); err != nil {
		return "", err
	}
	if sv == "media" || sv == samba.FoldersDir || pool == SystemPool {
		// Whoever has files open here would go on writing to the old state.
		media := filepath.Join(m.Paths.Media, pool)
		var stopped []string
		for _, s := range services {
			if out, _ := m.run(ctx, "systemctl", "is-active", s); strings.TrimSpace(out) == "active" {
				if _, err := m.run(ctx, "systemctl", "stop", s); err != nil {
					return "", err
				}
				stopped = append(stopped, s)
			}
		}
		defer func() {
			// A request that ran out of time must not leave the shares off.
			ctx := context.WithoutCancel(ctx)
			if pool == SystemPool {
				if _, e := m.run(ctx, "systemctl", "start", UsersUnit); e != nil {
					err = errors.Join(err, e)
				}
			} else if sv != "media" {
				// Its place in the pool is no mount of its own.
			} else if _, e := m.run(ctx, "systemctl", "start", unitOf(media)); e != nil {
				err = errors.Join(err, e)
			} else if e := m.Ensure(ctx, pool); e != nil {
				err = errors.Join(err, e)
			}
			for _, s := range stopped {
				if _, e := m.run(ctx, "systemctl", "start", s); e != nil {
					err = errors.Join(err, e)
				}
			}
		}()
		mounts := []string{unitOf(filepath.Join(media, ".snapshots")), unitOf(media)}
		if pool == SystemPool {
			mounts = []string{UsersUnit}
		} else if sv != "media" {
			mounts = nil
		}
		for _, u := range mounts {
			if _, err := m.run(ctx, "systemctl", "stop", u); err != nil {
				return "", err
			}
		}
	}
	root, err := os.OpenRoot(top)
	if err != nil {
		return "", err
	}
	defer root.Close()
	if err := exchange(root, w.Tmp, sv); err != nil {
		return "", err
	}
	// The state before is out of everybody's reach now: nothing is written
	// between this version and its end.
	if saved, err = m.create(ctx, pool, sv, fresh, true); err != nil {
		return "", errors.Join(fmt.Errorf("the state now was not saved, nothing changed: %w", err), exchange(root, w.Tmp, sv))
	}
	m.log().Info("subvolume put back", "pool", pool, "subvolume", sv, "id", id, "saved", saved)
	if _, err := m.run(ctx, "btrfs", "subvolume", "delete", fresh); err != nil {
		m.log().Warn("the replaced subvolume stays until the next hourly run", "path", fresh, "err", err)
		return saved, nil
	}
	w.done()
	return saved, nil
}
