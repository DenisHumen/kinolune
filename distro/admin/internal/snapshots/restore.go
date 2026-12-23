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
		if dir == "." && n == ".snapshots" {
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
// takes its place, after a snapshot of the state now. Returns the path of
// what was restored.
func (m *Manager) Restore(ctx context.Context, pool, sv, id, p string, replace bool) (string, error) {
	p, err := cleanPath(p)
	if err != nil {
		return "", err
	}
	if p == "." || p == ".snapshots" {
		return "", fmt.Errorf("%w: choose a file or a folder", ErrInvalid)
	}
	snap, live, err := m.roots(pool, sv, id)
	if err != nil {
		return "", err
	}
	defer snap.Close()
	defer live.Close()
	fi, err := snap.Lstat(p)
	if err != nil {
		return "", ErrNotFound
	}
	c := &Copier{From: snap, To: live}
	if err := parents(c, path.Dir(p)); err != nil {
		return "", err
	}
	to := p
	_, err = live.Lstat(p)
	exists := err == nil
	if exists && replace {
		if _, err := m.Create(ctx, pool, sv, true); err != nil {
			return "", fmt.Errorf("the state now was not saved, nothing changed: %w", err)
		}
	}
	if exists && !replace {
		t, _ := time.Parse(Layout, id)
		to = beside(p, fi.IsDir(), t, func(x string) bool { _, err := live.Lstat(x); return err == nil })
	}
	tmp := tempName(path.Dir(p))
	defer live.RemoveAll(tmp) //nolint:errcheck // gone after the rename
	if err := c.Copy(ctx, p, tmp); err != nil {
		return "", err
	}
	if exists && replace {
		old := tempName(path.Dir(p))
		if err := live.Rename(p, old); err != nil {
			return "", err
		}
		if err := live.Rename(tmp, to); err != nil {
			_ = live.Rename(old, p)
			return "", err
		}
		if err := live.RemoveAll(old); err != nil {
			return "", err
		}
	} else if err := live.Rename(tmp, to); err != nil {
		return "", err
	}
	m.log().Info("restored from a snapshot", "pool", pool, "subvolume", sv, "id", id, "replace", replace)
	return to, nil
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

func beside(p string, dir bool, t time.Time, taken func(string) bool) string {
	ext := path.Ext(p)
	if dir || ext == path.Base(p) {
		ext = ""
	}
	base := strings.TrimSuffix(p, ext) + " (" + t.Local().Format("2006-01-02 15-04")
	to := base + ")" + ext
	for i := 2; taken(to); i++ {
		to = fmt.Sprintf("%s, %d)%s", base, i, ext)
	}
	return to
}

// services that hold the media folder open.
var services = []string{"smb.service", "alpha-media.service"}

// Rollback puts the whole subvolume back to snapshot id. The state now
// becomes a snapshot first (its id is returned), so nothing is lost.
func (m *Manager) Rollback(ctx context.Context, pool, sv, id string) (saved string, err error) {
	if err := m.checkID(pool, sv, id); err != nil {
		return "", err
	}
	top := m.pool(pool)
	live, old := filepath.Join(top, sv), filepath.Join(top, "."+sv+"-old-"+m.now().UTC().Format(Layout))
	if sv == "media" {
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
			if _, e := m.run(ctx, "systemctl", "start", unitOf(media)); e != nil {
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
		for _, u := range []string{unitOf(filepath.Join(media, ".snapshots")), unitOf(media)} {
			if _, err := m.run(ctx, "systemctl", "stop", u); err != nil {
				return "", err
			}
		}
	}
	if saved, err = m.Create(ctx, pool, sv, true); err != nil {
		return "", err
	}
	if err := os.Rename(live, old); err != nil {
		return "", err
	}
	if _, err := m.run(ctx, "btrfs", "subvolume", "snapshot", m.PathOf(pool, sv, id), live); err != nil {
		return "", errors.Join(err, os.Rename(old, live))
	}
	m.log().Info("subvolume put back", "pool", pool, "subvolume", sv, "id", id, "saved", saved)
	if _, err := m.run(ctx, "btrfs", "subvolume", "delete", old); err != nil {
		m.log().Warn("the replaced subvolume stays", "path", old, "err", err)
	}
	return saved, nil
}
