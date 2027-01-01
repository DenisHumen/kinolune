// SPDX-License-Identifier: MPL-2.0

package files

import (
	"cmp"
	"context"
	"errors"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

// Version of a file: what a snapshot of the pool has (DIST-027).
type Version struct {
	ID   string    `json:"id"`
	Size int64     `json:"size"`
	Time time.Time `json:"time"`
	// Taken is when the snapshot was made.
	Taken time.Time `json:"taken"`
}

var versionRE = regexp.MustCompile(`^[0-9]{8}T[0-9]{6}Z$`)

// snapshots of the disk p lies on, and the path of p in each of them.
func (f *FS) snapshots(p string) (root *os.Root, rel string, err error) {
	if !f.Place.Versions {
		return nil, "", fs.ErrNotExist
	}
	if f.Kind == KindFolder {
		root, err = os.OpenRoot(filepath.Join(f.pool, "snapshots", samba.FoldersDir))
		return root, path.Join(f.sub, p), err
	}
	pool, rest, ok := strings.Cut(p, "/")
	if !ok {
		return nil, "", fs.ErrNotExist // the system disk has no snapshots
	}
	root, err = f.root.OpenRoot(path.Join(pool, ".snapshots"))
	return root, rest, err
}

// Versions of a file that differ, the newest first, without the one there is.
func (f *FS) VersionsOf(p string) ([]Version, error) {
	p, err := clean(p)
	if err != nil || p == "." {
		return nil, cmp.Or(err, ErrPath)
	}
	out := []Version{}
	root, rel, err := f.snapshots(p)
	if errors.Is(err, fs.ErrNotExist) {
		return out, nil
	}
	if err != nil {
		return nil, err
	}
	defer root.Close()
	d, err := root.Open(".")
	if err != nil {
		return nil, err
	}
	names, err := d.Readdirnames(-1)
	d.Close()
	if err != nil {
		return nil, err
	}
	slices.Sort(names)
	slices.Reverse(names)
	var last fs.FileInfo
	if fi, err := f.root.Stat(p); err == nil {
		last = fi
	}
	for _, n := range names {
		t, err := time.Parse(snapshots.Layout, n)
		if err != nil {
			continue
		}
		fi, err := root.Lstat(path.Join(n, rel))
		if err != nil || !fi.Mode().IsRegular() {
			continue
		}
		if last != nil && last.Size() == fi.Size() && last.ModTime().Equal(fi.ModTime()) {
			continue
		}
		last = fi
		out = append(out, Version{ID: n, Size: fi.Size(), Time: fi.ModTime().UTC(), Taken: t})
	}
	return out, nil
}

// Version opens a file as it was.
func (f *FS) Version(p, id string) (*os.File, fs.FileInfo, error) {
	p, err := clean(p)
	if err != nil || p == "." || !versionRE.MatchString(id) {
		return nil, nil, cmp.Or(err, ErrPath)
	}
	root, rel, err := f.snapshots(p)
	if err != nil {
		return nil, nil, err
	}
	defer root.Close()
	r, err := root.OpenFile(path.Join(id, rel), os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, nil, err
	}
	fi, err := r.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		r.Close()
		return nil, nil, cmp.Or(err, ErrPath)
	}
	return r, fi, nil
}

// RestoreVersion makes an older version the file again; the one there is goes
// to the trash.
func (f *FS) RestoreVersion(ctx context.Context, p, id string, tell func(Progress)) error {
	p, err := f.writable(p)
	if err != nil {
		return err
	}
	r, fi, err := f.Version(p, id)
	if err != nil {
		return err
	}
	defer r.Close()
	dir := path.Dir(p)
	if err := f.room(dir, fi.Size()); err != nil {
		return err
	}
	if err := f.mkdirs(dir); err != nil {
		return err
	}
	work, err := f.work(p)
	if err != nil {
		return err
	}
	tmp := path.Join(work, copyPrefix+token())
	at := Progress{Name: path.Base(p), Total: fi.Size()}
	if err := f.copyOpen(ctx, r, fi, f, tmp, func(n int64) { at.Done += n; tell(at) }); err != nil {
		_ = f.root.Remove(tmp)
		return err
	}
	if _, err := f.root.Lstat(p); err == nil {
		if err := f.Delete(p); err != nil {
			_ = f.root.Remove(tmp)
			return err
		}
	}
	return rename(f, tmp, f, p)
}
