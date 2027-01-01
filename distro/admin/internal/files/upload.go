// SPDX-License-Identifier: MPL-2.0

package files

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

func token() string { return strings.ToLower(rand.Text()) }

// Upload of one file, in as many parts as it takes.
//
// There is no list of uploads anywhere: what has arrived lies in the trash
// folder of the person, on the same disk, under a name made from what it is. The same file sent again
// (after the network went, the browser was closed, the server restarted)
// finds its beginning and goes on from there.
type Upload struct {
	// Path of the file to be; folders above it are made.
	Path string    `json:"path"`
	Size int64     `json:"size"`
	Time time.Time `json:"time,omitzero"`
	// Taken: what to do when the name is taken (Ask, Keep, Replace).
	Taken string `json:"taken,omitempty"`
}

// MaxFile is more than any disk here; it stops nonsense.
const MaxFile = 1 << 45

func (f *FS) part(u Upload, p string) (string, error) {
	t, _, err := f.trashOf(p)
	h := sha256.Sum256(fmt.Appendf(nil, "%s\x00%s\x00%d\x00%d", f.User, p, u.Size, u.Time.UnixMilli()))
	return path.Join(t, uploadPrefix+hex.EncodeToString(h[:16])), err
}

func (f *FS) uploadPath(u Upload) (string, error) {
	p, err := f.writable(u.Path)
	if err != nil {
		return "", err
	}
	if p == "." || u.Size < 0 || u.Size > MaxFile {
		return "", ErrPath
	}
	for _, n := range strings.Split(p, "/") {
		if err := ValidName(n); err != nil {
			// A folder that is there already may have any name.
			if i := strings.Index("/"+p+"/", "/"+n+"/"); i+len(n) >= len(p) || !f.isDir(p[:i+len(n)]) {
				return "", err
			}
		}
	}
	return p, nil
}

// Have tells how much of a file is here already, before its bytes are sent:
// the name may be taken, and there may be no room. Done: this very file is
// there, as after an answer that got lost or a folder that is sent again.
func (f *FS) Have(u Upload) (have int64, done bool, err error) {
	p, err := f.uploadPath(u)
	if err != nil {
		return 0, false, err
	}
	if u.Taken == Ask {
		if fi, err := f.root.Lstat(p); err == nil {
			if f.same(u, fi) {
				return u.Size, true, nil
			}
			return 0, false, ErrExists
		}
	}
	part, err := f.part(u, p)
	if err != nil {
		return 0, false, err
	}
	if fi, err := f.root.Lstat(part); err == nil {
		have = min(fi.Size(), u.Size)
	}
	dir := path.Dir(p)
	for dir != "." && !f.isDir(dir) {
		if _, err := f.root.Stat(dir); err == nil {
			break
		}
		dir = path.Dir(dir)
	}
	return have, false, f.room(dir, u.Size-have)
}

func (f *FS) same(u Upload, fi fs.FileInfo) bool {
	return fi.Mode().IsRegular() && fi.Size() == u.Size && !u.Time.IsZero() && fi.ModTime().UnixMilli() == u.Time.UnixMilli()
}

// Put writes the bytes of r from offset on. With a name the file is
// whole; it may differ from the one asked for.
func (f *FS) Put(u Upload, offset int64, r io.Reader) (have int64, name string, err error) {
	p, err := f.uploadPath(u)
	if err != nil {
		return 0, "", err
	}
	if err := f.mkdirs(path.Dir(p)); err != nil {
		return 0, "", err
	}
	part, err := f.part(u, p)
	if err != nil {
		return 0, "", err
	}
	if err := f.private(path.Dir(part)); err != nil {
		return 0, "", err
	}
	w, err := f.root.OpenFile(part, os.O_WRONLY|os.O_CREATE|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return 0, "", err
	}
	defer w.Close()
	// The part before this one may still be on its way out after the network
	// went: two of them would mix.
	if err := unix.Flock(int(w.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		return 0, "", ErrBusy
	}
	fi, err := w.Stat()
	if err != nil {
		return 0, "", err
	}
	if fi.Size() != offset || offset > u.Size {
		return fi.Size(), "", ErrOffset
	}
	if offset == 0 {
		if err := f.room(path.Dir(p), u.Size); err != nil {
			_ = f.root.Remove(part)
			return 0, "", err
		}
	}
	if _, err := w.Seek(offset, io.SeekStart); err != nil {
		return offset, "", err
	}
	n, err := io.Copy(w, io.LimitReader(r, u.Size-offset))
	have = offset + n
	if err != nil {
		return have, "", err
	}
	if have < u.Size {
		return have, "", nil
	}
	if err := f.finish(w, part, u.Time); err != nil {
		return have, "", err
	}
	want := p
	for range 100 {
		err = rename(f, part, f, p)
		if !errors.Is(err, fs.ErrExist) {
			break
		}
		switch u.Taken {
		case Keep:
			p = f.free(want)
		case Replace:
			if err := f.Delete(p); err != nil {
				return have, "", err
			}
		default:
			if fi, err := f.root.Lstat(p); err == nil && f.same(u, fi) {
				_ = f.root.Remove(part)
				return have, p, nil
			}
			return have, "", ErrExists
		}
	}
	return have, p, err
}

// Forget what has arrived of a file: the person gave up on it.
func (f *FS) Forget(u Upload) error {
	p, err := f.uploadPath(u)
	if err != nil {
		return err
	}
	part, err := f.part(u, p)
	if err != nil {
		return err
	}
	if err := f.root.Remove(part); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

// PartAge: what arrived of a file waits for the rest that long.
const PartAge = 7 * 24 * time.Hour

// Leftover tells whether a name is a part of an upload or of a copy that
// nobody finishes any more.
func Leftover(fi fs.FileInfo, now time.Time) bool {
	return (strings.HasPrefix(fi.Name(), uploadPrefix) || strings.HasPrefix(fi.Name(), copyPrefix)) && now.Sub(fi.ModTime()) > PartAge
}
