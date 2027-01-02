// SPDX-License-Identifier: MPL-2.0

package files

import (
	"archive/zip"
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Entry of a folder.
type Entry struct {
	Name string    `json:"name"`
	Dir  bool      `json:"dir,omitempty"`
	Size int64     `json:"size"`
	Time time.Time `json:"time"`
	// Hidden: a name that begins with a dot.
	Hidden bool `json:"hidden,omitempty"`
}

// MaxEntries of one answer; a folder with more is cut, and says so.
const MaxEntries = 20000

func device(fi fs.FileInfo) uint64 {
	if st, ok := fi.Sys().(*syscall.Stat_t); ok {
		return uint64(st.Dev) //nolint:unconvert // differs between systems
	}
	return 0
}

func owner(fi fs.FileInfo) int {
	if st, ok := fi.Sys().(*syscall.Stat_t); ok {
		return int(st.Uid)
	}
	return -1
}

func entry(fi fs.FileInfo) Entry {
	e := Entry{Name: fi.Name(), Dir: fi.IsDir(), Time: fi.ModTime().UTC(), Hidden: strings.HasPrefix(fi.Name(), ".")}
	if !e.Dir {
		e.Size = fi.Size()
	}
	return e
}

// inTrash: a path in the trash is the path the thing had in the place. A pool
// inside Media keeps its own trash, so its name leads there.
func (f *FS) inTrash(p string) (trash, rel string) {
	if f.Kind == KindMedia && p != "." {
		first, rest, _ := strings.Cut(p, "/")
		if t := path.Join(first, samba.Trash, f.User); f.isDir(t) {
			return t, cmp.Or(rest, ".")
		}
	}
	return path.Join(samba.Trash, f.User), p
}

func (f *FS) isDir(p string) bool {
	fi, err := f.root.Lstat(p)
	return err == nil && fi.IsDir()
}

func (f *FS) names(dir string) []fs.DirEntry {
	d, err := f.root.Open(dir)
	if err != nil {
		return nil
	}
	defer d.Close()
	list, _ := d.ReadDir(MaxEntries * 2)
	return list
}

// List a folder, folders first.
func (f *FS) List(dir string) (out []Entry, more bool, err error) {
	dir, err = clean(dir)
	if err != nil {
		return nil, false, err
	}
	return f.list(dir)
}

func (f *FS) list(dir string) (out []Entry, more bool, err error) {
	d, err := f.openDir(dir)
	if err != nil {
		return nil, false, err
	}
	defer d.Close()
	out = []Entry{}
	for {
		list, err := d.ReadDir(1024)
		for _, e := range list {
			if ours(e.Name()) {
				continue
			}
			fi, err := f.root.Stat(path.Join(dir, e.Name()))
			if err != nil || !fi.IsDir() && !fi.Mode().IsRegular() {
				continue // a link that leads out, a device, or gone since
			}
			if len(out) == MaxEntries {
				return out, true, nil
			}
			n := entry(fi)
			n.Name = e.Name()
			out = append(out, n)
		}
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, false, err
		}
	}
	slices.SortFunc(out, func(a, b Entry) int {
		if a.Dir != b.Dir {
			if a.Dir {
				return -1
			}
			return 1
		}
		return cmp.Or(strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)), strings.Compare(a.Name, b.Name))
	})
	return out, false, nil
}

func (f *FS) openDir(dir string) (*os.File, error) {
	return f.root.OpenFile(dir, os.O_RDONLY|syscall.O_DIRECTORY, 0)
}

// File opens a file to read it.
func (f *FS) File(p string) (*os.File, fs.FileInfo, error) {
	p, err := clean(p)
	if err != nil || p == "." {
		return nil, nil, ErrPath
	}
	return f.file(p)
}

func (f *FS) file(p string) (*os.File, fs.FileInfo, error) {
	// A pipe would wait for a writer for ever.
	r, err := f.root.OpenFile(p, os.O_RDONLY|syscall.O_NONBLOCK, 0)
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

// Mkdir makes a folder in dir.
func (f *FS) Mkdir(dir, name string) error {
	dir, err := f.writable(dir)
	if err != nil {
		return err
	}
	if err := ValidName(name); err != nil {
		return err
	}
	return f.mkdir(path.Join(dir, name))
}

func (f *FS) mkdir(p string) error {
	if err := f.root.Mkdir(p, 0o700); err != nil {
		return err
	}
	return f.root.Chmod(p, f.Place.dir)
}

// mkdirs makes dir and what is missing above it.
func (f *FS) mkdirs(dir string) error {
	if dir == "." {
		return nil
	}
	if fi, err := f.root.Stat(dir); err == nil {
		if !fi.IsDir() {
			return ErrExists
		}
		return nil
	}
	if err := f.mkdirs(path.Dir(dir)); err != nil {
		return err
	}
	if err := f.mkdir(dir); err != nil && !errors.Is(err, fs.ErrExist) {
		return err
	}
	return nil
}

func (f *FS) writable(p string) (string, error) {
	p, err := clean(p)
	if err == nil && !f.Write {
		err = ErrReadOnly
	}
	return p, err
}

// rename without replacing anything, unlike rename(2).
func rename(from *FS, a string, to *FS, b string) error {
	da, err := from.openDir(path.Dir(a))
	if err != nil {
		return err
	}
	defer da.Close()
	db, err := to.openDir(path.Dir(b))
	if err != nil {
		return err
	}
	defer db.Close()
	err = unix.Renameat2(int(da.Fd()), path.Base(a), int(db.Fd()), path.Base(b), unix.RENAME_NOREPLACE)
	if errors.Is(err, unix.EINVAL) && !strings.HasPrefix(b+"/", a+"/") {
		// A file system without the flag (exFAT, NTFS of a disk from elsewhere).
		if _, lerr := to.root.Lstat(b); lerr == nil {
			return ErrExists
		}
		err = unix.Renameat(int(da.Fd()), path.Base(a), int(db.Fd()), path.Base(b))
	}
	return err
}

// renameAt is rename; a test makes two disks of one with it.
var renameAt = rename

// Free is a name in dir that nobody has: "name (2).ext".
func (f *FS) free(p string) string {
	ext := path.Ext(p)
	if ext == path.Base(p) || f.isDir(p) {
		ext = ""
	}
	stem := strings.TrimSuffix(p, ext)
	for n := 2; ; n++ {
		at := fmt.Sprintf("%s (%d)%s", stem, n, ext)
		if _, err := f.root.Lstat(at); errors.Is(err, fs.ErrNotExist) || n > 9999 {
			return at
		}
	}
}

// Delete puts p into the trash; where the folder has none, it is gone.
func (f *FS) Delete(p string) error {
	p, err := f.writable(p)
	if err != nil {
		return err
	}
	if p == "." || f.isTop(p) {
		return ErrPath
	}
	if !f.Place.Trash {
		if _, err := f.root.Lstat(p); err != nil {
			return err
		}
		return f.root.RemoveAll(p)
	}
	trash, rel, err := f.trashOf(p)
	if err != nil {
		return err
	}
	if err := f.private(trash); err != nil {
		return err
	}
	to := path.Join(trash, rel)
	if err := f.private(path.Dir(to)); err != nil {
		return err
	}
	for range 100 {
		err = rename(f, p, f, to)
		if !errors.Is(err, fs.ErrExist) {
			break
		}
		to = f.free(path.Join(trash, rel))
	}
	if err != nil {
		return err
	}
	f.touch(to)
	return nil
}

// isTop: a pool inside Media is a mount; it is not a folder to delete.
func (f *FS) isTop(p string) bool {
	a, err1 := f.root.Lstat(p)
	b, err2 := f.root.Lstat(path.Dir(p))
	return err1 == nil && err2 == nil && a.IsDir() && device(a) != device(b)
}

// private folders inside the trash, for the person only.
func (f *FS) private(dir string) error {
	if dir == "." || f.isDir(dir) {
		return nil
	}
	if err := f.private(path.Dir(dir)); err != nil {
		return err
	}
	if err := f.root.Mkdir(dir, 0o700); err != nil {
		if !errors.Is(err, fs.ErrExist) {
			return err
		}
		if !f.isDir(dir) {
			return ErrExists
		}
	}
	return nil
}

// touch: the month in the trash counts from the time of access, as Samba's
// recycle sets it, or from the last rename. The time of the change stays.
// Only the owner may set times (BUG-867): a file of somebody else in a deleted
// folder is renamed and back, which says the same to emptyTrash. What lies in
// a folder where the person may not write keeps its old times.
func (f *FS) touch(p string) {
	fi, err := f.root.Lstat(p)
	if err != nil {
		return
	}
	if fi.IsDir() {
		for _, e := range f.names(p) {
			f.touch(path.Join(p, e.Name()))
		}
	}
	if fi.Mode()&fs.ModeSymlink == 0 && f.root.Chtimes(p, time.Now(), fi.ModTime()) == nil || fi.IsDir() {
		return
	}
	if other := f.free(p); rename(f, p, f, other) == nil {
		_ = rename(f, other, f, p)
	}
}

// InTrash lists the trash, or a folder in it.
func (f *FS) InTrash(dir string) ([]Entry, bool, error) {
	dir, err := clean(dir)
	if err != nil {
		return nil, false, err
	}
	t, rel := f.inTrash(dir)
	out, more, err := f.list(path.Join(t, rel))
	if dir != "." {
		return out, more, err
	}
	if errors.Is(err, fs.ErrNotExist) {
		out, err = []Entry{}, nil // nothing was deleted yet
	}
	if f.Kind != KindMedia || err != nil {
		return out, more, err
	}
	for _, e := range f.names(".") {
		t := path.Join(e.Name(), samba.Trash, f.User)
		if !e.IsDir() || ours(e.Name()) || len(f.names(t)) == 0 {
			continue
		}
		fi, err := f.root.Lstat(t)
		if err != nil || slices.ContainsFunc(out, func(x Entry) bool { return x.Name == e.Name() }) {
			continue
		}
		n := entry(fi)
		n.Name, n.Hidden = e.Name(), false
		out = append([]Entry{n}, out...)
	}
	return out, more, nil
}

// Restore p from the trash to where it was; under another name when
// something is there now. It returns the path it has.
func (f *FS) Restore(p string) (string, error) {
	p, err := f.writable(p)
	if err != nil {
		return "", err
	}
	t, rel := f.inTrash(p)
	if p == "." || rel == "." {
		return "", ErrPath
	}
	if err := f.mkdirs(path.Dir(p)); err != nil {
		return "", err
	}
	to := p
	for range 100 {
		err = rename(f, path.Join(t, rel), f, to)
		if !errors.Is(err, fs.ErrExist) {
			break
		}
		to = f.free(p)
	}
	if err != nil {
		return "", err
	}
	f.prune(path.Join(t, path.Dir(rel)), t)
	return to, nil
}

// Erase p in the trash for good; "" empties it.
func (f *FS) Erase(p string) error {
	p, err := f.writable(p)
	if err != nil {
		return err
	}
	t, rel := f.inTrash(p)
	if rel != "." {
		if _, err := f.root.Lstat(path.Join(t, rel)); err != nil {
			return err
		}
		if err := f.root.RemoveAll(path.Join(t, rel)); err != nil {
			return err
		}
		f.prune(path.Join(t, path.Dir(rel)), t)
		return nil
	}
	all := []string{t}
	if p == "." && f.Kind == KindMedia {
		for _, e := range f.names(".") {
			if e.IsDir() && !ours(e.Name()) {
				all = append(all, path.Join(e.Name(), samba.Trash, f.User))
			}
		}
	}
	for _, t := range all {
		for _, e := range f.names(t) {
			if ours(e.Name()) {
				continue // a file on its way here
			}
			err = errors.Join(err, f.root.RemoveAll(path.Join(t, e.Name())))
		}
	}
	return err
}

// prune empty folders up to the trash itself.
func (f *FS) prune(dir, top string) {
	for dir != top && strings.HasPrefix(dir, top+"/") && f.root.Remove(dir) == nil {
		dir = path.Dir(dir)
	}
}

// Progress of a long work.
type Progress struct {
	Name  string `json:"name,omitempty"`
	Done  int64  `json:"done"`
	Total int64  `json:"total"`
}

// What to do when the name is taken.
const (
	Ask     = ""        // ErrExists
	Keep    = "keep"    // both, the new one as "name (2)"
	Replace = "replace" // the old one goes to the trash
)

// Move p of f to the folder dir of to, as name. Copy leaves it where it is.
func (f *FS) Move(ctx context.Context, p string, to *FS, dir, name string, cp bool, taken string, tell func(Progress)) (string, error) {
	p, err := clean(p)
	if err != nil || p == "." || !cp && f.isTop(p) {
		return "", cmp.Or(err, ErrPath)
	}
	if !cp && !f.Write {
		return "", ErrReadOnly
	}
	dir, err = to.writable(dir)
	if err != nil {
		return "", err
	}
	if name == "" {
		name = path.Base(p)
	} else if err := ValidName(name); err != nil {
		return "", err
	}
	src, err := f.root.Stat(p)
	if err != nil {
		return "", err
	}
	dst := path.Join(dir, name)
	replace := false
	if src.IsDir() && f.inside(src, to, dir) {
		return "", ErrInside
	}
	if fi, err := to.root.Lstat(dst); err == nil {
		same := os.SameFile(fi, src)
		switch {
		case same && !cp && path.Base(p) != name && f.ID == to.ID && path.Dir(p) == dir:
			// Only the case of letters, on a disk that does not tell them apart.
			return dst, f.root.Rename(p, dst)
		case same && !cp:
			return dst, nil
		case taken == Keep || same:
			dst = to.free(dst)
		case taken == Replace:
			// The folder would go with the source in it (BUG-922).
			if f.inside(fi, f, path.Dir(p)) {
				return "", ErrHolds
			}
			replace = true
		default:
			return "", ErrExists
		}
	}
	// The old one goes only when the new one is there to take its place: a copy
	// may find no room, or be cut off (BUG-927).
	clear := func() error {
		if !replace {
			return nil
		}
		replace = false
		if err := to.Delete(dst); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		return nil
	}
	if !cp {
		err := renameAt(f, p, to, dst)
		if replace && (errors.Is(err, fs.ErrExist) || errors.Is(err, ErrExists)) {
			// The name is looked at before the disks are.
			if at, e := to.root.Stat(dir); e != nil {
				return "", e
			} else if device(at) != device(src) {
				err = unix.EXDEV
			} else if err = clear(); err == nil {
				err = renameAt(f, p, to, dst)
			}
		}
		if err == nil {
			to.fixModes(ctx, dst, f)
			return dst, nil
		}
		if !errors.Is(err, unix.EXDEV) {
			return "", err
		}
	}
	work, err := to.work(dst)
	if err != nil {
		return "", err
	}
	tmp := path.Join(work, copyPrefix+token())
	made, err := f.copyAll(ctx, p, to, tmp, tell)
	if err != nil {
		_ = to.root.RemoveAll(tmp)
		return "", err
	}
	if err := clear(); err != nil {
		_ = to.root.RemoveAll(tmp)
		return "", err
	}
	if err := renameAt(to, tmp, to, dst); err != nil {
		_ = to.root.RemoveAll(tmp)
		return "", err
	}
	if !cp {
		// Two disks, each with its own time of writing: after a power cut the old
		// files could be gone and the new ones still have no name (BUG-926).
		if err := flush(to, path.Dir(dst)); err != nil {
			return dst, err
		}
		return dst, f.eraseCopied(made)
	}
	return dst, nil
}

// flush brings everything written to the disk of dir down to it.
var flush = func(f *FS, dir string) error {
	d, err := f.openDir(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	return unix.Syncfs(int(d.Fd()))
}

// copied is one file or folder of the source as it was before its copy.
type copied struct {
	p  string
	fi fs.FileInfo
}

// eraseCopied erases what was copied, folders after what is in them. A copy may
// take hours: what came or changed meanwhile, and links, stay (BUG-923).
func (f *FS) eraseCopied(made []copied) error {
	left := false
	// Another name of a file erased here: the erasing changed its ctime.
	type inode struct{ dev, ino uint64 }
	gone := map[inode]bool{}
	for _, m := range slices.Backward(made) {
		fi, err := f.root.Lstat(m.p)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		st, ok := fi.Sys().(*syscall.Stat_t)
		if !ok {
			return ErrLeft
		}
		id := inode{uint64(st.Dev), st.Ino} //nolint:unconvert // differs between systems
		if !fi.IsDir() && !unchanged(m.fi, fi, gone[id]) {
			left = true
			continue
		}
		if err := f.root.Remove(m.p); errors.Is(err, unix.ENOTEMPTY) {
			left = true
		} else if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if !fi.IsDir() && st.Nlink > 1 {
			gone[id] = true
		}
	}
	if left {
		return ErrLeft
	}
	return nil
}

// unchanged since a; linked: only its ctime may differ.
func unchanged(a, b fs.FileInfo, linked bool) bool {
	x, ok1 := a.Sys().(*syscall.Stat_t)
	y, ok2 := b.Sys().(*syscall.Stat_t)
	return ok1 && ok2 && os.SameFile(a, b) && a.Size() == b.Size() && a.ModTime().Equal(b.ModTime()) && (linked || x.Ctim == y.Ctim)
}

// inside: dir of to is src or below it.
func (f *FS) inside(src fs.FileInfo, to *FS, dir string) bool {
	for {
		if fi, err := to.root.Stat(dir); err == nil && os.SameFile(fi, src) {
			return true
		}
		if dir == "." {
			return false
		}
		dir = path.Dir(dir)
	}
}

// fixModes after a rename between places: a personal file becomes one of the
// family, and the other way round.
func (f *FS) fixModes(ctx context.Context, p string, from *FS) {
	if f.Place.file == from.Place.file || ctx.Err() != nil {
		return
	}
	fi, err := f.root.Lstat(p)
	if err != nil {
		return
	}
	gid := os.Getegid()
	_ = f.root.Lchown(p, -1, gid)
	switch {
	case fi.IsDir():
		_ = f.root.Chmod(p, f.Place.dir)
		for _, e := range f.names(p) {
			f.fixModes(ctx, path.Join(p, e.Name()), from)
		}
	case fi.Mode().IsRegular():
		_ = f.root.Chmod(p, f.Place.file)
	}
}

func (f *FS) walk(ctx context.Context, p string, visit func(p string, fi fs.FileInfo) error) error {
	fi, err := f.root.Lstat(p)
	if err != nil {
		return err
	}
	if err := cmp.Or(ctx.Err(), visit(p, fi)); err != nil || !fi.IsDir() {
		return err
	}
	d, err := f.openDir(p)
	if err != nil {
		return err
	}
	list, err := d.ReadDir(-1)
	d.Close()
	if err != nil {
		return err
	}
	for _, e := range list {
		if ours(e.Name()) {
			continue
		}
		if err := f.walk(ctx, path.Join(p, e.Name()), visit); err != nil {
			return err
		}
	}
	return nil
}

// copyAll returns what it copied, a folder before what is in it.
func (f *FS) copyAll(ctx context.Context, p string, to *FS, tmp string, tell func(Progress)) ([]copied, error) {
	var all Progress
	if err := f.walk(ctx, p, func(_ string, fi fs.FileInfo) error {
		if fi.Mode().IsRegular() {
			all.Total += fi.Size()
		}
		return nil
	}); err != nil {
		return nil, err
	}
	tell(all)
	type made struct {
		p string
		t time.Time
	}
	var dirs []made
	var out []copied
	err := f.walk(ctx, p, func(at string, fi fs.FileInfo) error {
		dst := tmp + strings.TrimPrefix(at, p)
		switch {
		case fi.IsDir():
			dirs = append(dirs, made{dst, fi.ModTime()})
			out = append(out, copied{at, fi})
			return to.mkdir(dst)
		case !fi.Mode().IsRegular():
			return nil // links and devices stay behind
		}
		out = append(out, copied{at, fi})
		all.Name = path.Base(at)
		// What is left, because up to here it may have cost no space: see copyOpen.
		left := all.Total - all.Done
		return f.copyFile(ctx, at, to, dst, left, func(n int64) { all.Done += n; tell(all) })
	})
	for _, d := range slices.Backward(dirs) {
		_ = to.root.Chtimes(d.p, time.Time{}, d.t)
	}
	return out, err
}

// step of a copy between two looks at the clock.
const step = 64 << 20

func (f *FS) copyFile(ctx context.Context, p string, to *FS, dst string, need int64, tell func(int64)) error {
	r, fi, err := f.file(p)
	if err != nil {
		return err
	}
	defer r.Close()
	return f.copyOpen(ctx, r, fi, to, dst, need, tell)
}

// clone shares the blocks of r with w, on btrfs.
var clone = func(w, r *os.File) error { return unix.IoctlFileClone(int(w.Fd()), int(r.Fd())) }

// copyOpen copies one file. Within one btrfs the blocks are shared and nothing
// is asked about space: a move of 500 GB between two folders of one disk needs
// none (BUG-894). Otherwise need bytes have to fit, this file and those after it.
func (f *FS) copyOpen(ctx context.Context, r *os.File, fi fs.FileInfo, to *FS, dst string, need int64, tell func(int64)) error {
	w, err := to.root.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	defer w.Close()
	if clone(w, r) == nil {
		tell(fi.Size()) // the same blocks, on btrfs
	} else {
		if err := to.room(path.Dir(dst), need); err != nil {
			return err
		}
		for {
			if err := ctx.Err(); err != nil {
				return err
			}
			n, err := io.CopyN(w, r, step) // inside the kernel where it can
			tell(n)
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				return err
			}
		}
	}
	return to.finish(w, dst, fi.ModTime())
}

// finish a new file: its rights and time, and on the disk for sure.
func (f *FS) finish(w *os.File, p string, t time.Time) error {
	if err := w.Chmod(f.Place.file); err != nil && !errors.Is(err, unix.EPERM) {
		return err
	}
	if err := w.Sync(); err != nil {
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	if !t.IsZero() {
		_ = f.root.Chtimes(p, time.Now(), t)
	}
	return nil
}

// room: whether n bytes fit next to dir, leaving something for the system.
func (f *FS) room(dir string, n int64) error {
	d, err := f.openDir(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	var st unix.Statfs_t
	if unix.Fstatfs(int(d.Fd()), &st) == nil && int64(st.Bavail)*int64(st.Bsize)-n < 64<<20 { //nolint:unconvert // differs between systems
		return ErrNoRoom
	}
	return nil
}

// Zip writes paths of dir as one archive. Films are packed already, so
// nothing is compressed.
func (f *FS) Zip(ctx context.Context, dir string, names []string, out io.Writer) error {
	dir, err := clean(dir)
	if err != nil {
		return err
	}
	z := zip.NewWriter(out)
	for _, name := range names {
		if ours(name) || strings.Contains(name, "/") || !fs.ValidPath(name) {
			return ErrPath
		}
		err := f.walk(ctx, path.Join(dir, name), func(p string, fi fs.FileInfo) error {
			rel := strings.TrimPrefix(p, dir+"/")
			h := &zip.FileHeader{Name: rel, Method: zip.Store, Modified: fi.ModTime()}
			switch {
			case fi.IsDir():
				h.Name += "/"
				_, err := z.CreateHeader(h)
				return err
			case !fi.Mode().IsRegular():
				return nil
			}
			r, _, err := f.file(p)
			if errors.Is(err, fs.ErrPermission) || errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			if err != nil {
				return err
			}
			defer r.Close()
			w, err := z.CreateHeader(h)
			if err == nil {
				_, err = io.Copy(w, r)
			}
			return err
		})
		if err != nil {
			return err // without the end of the archive it is seen as broken
		}
	}
	return z.Close()
}
