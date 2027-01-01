// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"strconv"
	"strings"
	"syscall"
)

// Copier copies trees between two os.Roots as root. Users can write in the
// destination, so nothing here ever leaves it: a link planted there cannot
// lead a file of root's into /etc (checked with cp, which follows it).
type Copier struct {
	From, To *os.Root
	// Owner maps a file's owner (nil: kept). A restore from a backup of
	// another machine maps by name.
	Owner func(uid, gid int) (int, int)
	// Files and Bytes copied, special files (sockets, devices) skipped.
	Files, Skipped int
	Bytes          int64
	// Twin is a file below Twins that has the same content and lies on the
	// disks of To ("": none): its blocks are shared instead of copied.
	Twins *os.Root
	Twin  func(fi fs.FileInfo) string
	// Progress hears of bytes as they are written (nil: nobody asks).
	Progress func(n int64)
}

// counted tells progress what goes into w.
type counted struct {
	w        io.Writer
	progress func(int64)
}

func (c counted) Write(p []byte) (int, error) {
	n, err := c.w.Write(p)
	c.progress(int64(n))
	return n, err
}

// ficlone is ioctl FICLONE: the copy shares the blocks of the original.
const ficlone = 0x40049409

const (
	aclAccess  = "system.posix_acl_access"
	aclDefault = "system.posix_acl_default"
)

// Copy src to dst (which must not exist) with everything in it.
func (c *Copier) Copy(ctx context.Context, src, dst string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	fi, err := c.From.Lstat(src)
	if err != nil {
		return err
	}
	switch {
	case fi.IsDir():
		if err := c.To.Mkdir(dst, 0o700); err != nil {
			return err
		}
		names, err := readNames(c.From, src)
		if err != nil {
			return err
		}
		for _, n := range names {
			if strings.HasPrefix(n, tempPrefix) {
				continue // a restore was under way when this version was made
			}
			if err := c.Copy(ctx, path.Join(src, n), path.Join(dst, n)); err != nil {
				return err
			}
		}
		// Last: its time, and rights that may not let us write.
		return c.Dress(src, dst)
	case fi.Mode().IsRegular():
		return c.file(src, dst, fi)
	case fi.Mode()&fs.ModeSymlink != 0:
		to, err := c.From.Readlink(src)
		if err != nil {
			return err
		}
		if err := c.To.Symlink(to, dst); err != nil {
			return err
		}
		uid, gid := c.owner(fi)
		return c.To.Lchown(dst, uid, gid)
	}
	c.Skipped++
	return nil
}

func readNames(r *os.Root, dir string) ([]string, error) {
	d, err := r.Open(dir)
	if err != nil {
		return nil, err
	}
	defer d.Close()
	return d.Readdirnames(-1)
}

func (c *Copier) owner(fi fs.FileInfo) (int, int) {
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, 0
	}
	if c.Owner != nil {
		return c.Owner(int(st.Uid), int(st.Gid))
	}
	return int(st.Uid), int(st.Gid)
}

func (c *Copier) file(src, dst string, fi fs.FileInfo) error {
	in, err := c.From.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := c.To.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	defer out.Close()
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, out.Fd(), ficlone, in.Fd()); e != 0 && !c.twin(out, fi) {
		w := io.Writer(out)
		if c.Progress != nil {
			w = counted{out, c.Progress}
		}
		if _, err := io.Copy(w, in); err != nil {
			return err
		}
	} else if c.Progress != nil {
		c.Progress(fi.Size())
	}
	if err := c.dress(in, out, fi); err != nil {
		return err
	}
	c.Files++
	c.Bytes += fi.Size()
	return out.Close()
}

func (c *Copier) twin(out *os.File, fi fs.FileInfo) bool {
	if c.Twin == nil {
		return false
	}
	p := c.Twin(fi)
	if p == "" {
		return false
	}
	in, err := c.Twins.Open(p)
	if err != nil {
		return false // cleaned away meanwhile
	}
	defer in.Close()
	if st, err := in.Stat(); err != nil || !st.Mode().IsRegular() || st.Size() != fi.Size() || !st.ModTime().Equal(fi.ModTime()) {
		return false
	}
	_, _, e := syscall.Syscall(syscall.SYS_IOCTL, out.Fd(), ficlone, in.Fd())
	return e == 0
}

// Dress gives the folder dst the owner, rights and time of src.
func (c *Copier) Dress(src, dst string) error {
	in, err := c.From.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := c.To.Open(dst)
	if err != nil {
		return err
	}
	defer out.Close()
	fi, err := in.Stat()
	if err != nil {
		return err
	}
	return c.dress(in, out, fi)
}

// dress works on open files only: a path could have been swapped meanwhile.
func (c *Copier) dress(in, out *os.File, fi fs.FileInfo) error {
	uid, gid := c.owner(fi)
	if err := out.Chown(uid, gid); err != nil {
		return err
	}
	mode := fi.Mode().Perm()
	if fi.IsDir() {
		mode |= fi.Mode() & (fs.ModeSetgid | fs.ModeSticky)
	}
	if err := out.Chmod(mode); err != nil {
		return err
	}
	if err := c.xattrs(in, out); err != nil {
		return err
	}
	// To the nanosecond: a time cut short would show the file as changed.
	mtime := syscall.NsecToTimespec(fi.ModTime().UnixNano())
	atime := mtime
	if st, ok := fi.Sys().(*syscall.Stat_t); ok {
		atime = st.Atim // in the trash of a folder: when the file was deleted
	}
	return syscall.UtimesNano(proc(out), []syscall.Timespec{atime, mtime})
}

func proc(f *os.File) string { return "/proc/self/fd/" + strconv.Itoa(int(f.Fd())) }

// xattrs copies what Samba keeps in user.* (streams, DOS attributes) and
// the POSIX ACLs. SELinux labels come from the destination folder.
func (c *Copier) xattrs(in, out *os.File) error {
	buf := make([]byte, 64<<10)
	n, err := syscall.Listxattr(proc(in), buf)
	if err != nil {
		if errors.Is(err, syscall.ENOTSUP) {
			return nil
		}
		return fmt.Errorf("listxattr %s: %w", in.Name(), err)
	}
	for _, name := range strings.Split(strings.TrimRight(string(buf[:n]), "\x00"), "\x00") {
		acl := name == aclAccess || name == aclDefault
		if !acl && !strings.HasPrefix(name, "user.") {
			continue
		}
		val := make([]byte, 64<<10)
		k, err := syscall.Getxattr(proc(in), name, val)
		if err != nil {
			return fmt.Errorf("getxattr %s %s: %w", in.Name(), name, err)
		}
		val = val[:k]
		if acl && c.Owner != nil {
			val = mapACL(val, c.Owner)
		}
		if err := syscall.Setxattr(proc(out), name, val, 0); err != nil && !errors.Is(err, syscall.ENOTSUP) {
			return fmt.Errorf("setxattr %s %s: %w", out.Name(), name, err)
		}
	}
	return nil
}

// mapACL maps the named users and groups of a POSIX ACL (version 2: a
// 4-byte header, then 8-byte entries tag, rights, id). An entry whose owner
// maps to root is somebody unknown here: it is dropped.
func mapACL(v []byte, owner func(int, int) (int, int)) []byte {
	const aclUser, aclGroup = 0x02, 0x08
	if len(v) < 4 || (len(v)-4)%8 != 0 {
		return v
	}
	out := append([]byte{}, v[:4]...)
	seen := map[[2]uint32]bool{}
	for e := v[4:]; len(e) > 0; e = e[8:] {
		x := append([]byte{}, e[:8]...)
		tag, id := binary.LittleEndian.Uint16(x), binary.LittleEndian.Uint32(x[4:])
		if tag == aclUser || tag == aclGroup {
			u, g := owner(int(id), int(id))
			to := u
			if tag == aclGroup {
				to = g
			}
			if to == 0 && id != 0 || seen[[2]uint32{uint32(tag), uint32(to)}] {
				continue
			}
			seen[[2]uint32{uint32(tag), uint32(to)}] = true
			binary.LittleEndian.PutUint32(x[4:], uint32(to))
		}
		out = append(out, x...)
	}
	return out
}

// tempPrefix of what a restore prepares in the live folder; Samba hides it
// (samba.Render).
const tempPrefix = ".kinolune-restore-"

func tempName(dir string) string {
	var b [6]byte
	_, _ = rand.Read(b[:])
	return path.Join(dir, tempPrefix+hex.EncodeToString(b[:]))
}
