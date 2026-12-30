// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// pending is a replacement under way, written down before it starts, so that
// a power cut in the middle neither loses the state before nor leaves a
// hidden copy for ever. The new state is made beside under the name Tmp and
// swapped with the old one in one step: there is no moment without either.
type pending struct {
	Kind string `json:"kind"` // file, subvolume
	Pool string `json:"pool"`
	Sub  string `json:"subvolume"`
	Tmp  string `json:"tmp"`
	// Fresh tells the new state (inode of the file, UUID of the subvolume):
	// if Tmp is something else, the swap has happened and Tmp is the old one.
	Fresh string `json:"fresh,omitempty"`
	// Path that is replaced and the version made just before (file).
	Path  string `json:"path,omitempty"`
	Saved string `json:"saved,omitempty"`

	file string
}

func (m *Manager) begin(p *pending) error {
	p.file = filepath.Join(m.Dir, "pending-"+strings.TrimPrefix(tempName(""), tempPrefix)+".json")
	return m.note(p)
}

func (m *Manager) note(p *pending) error {
	if err := os.MkdirAll(m.Dir, 0o700); err != nil {
		return err
	}
	b, err := json.Marshal(p)
	if err != nil {
		return err
	}
	return samba.WriteAtomic(p.file, b, 0o600)
}

func (p *pending) done() { _ = os.Remove(p.file) }

// mend ends the replacements that were cut off; under the lock.
func (m *Manager) mend(ctx context.Context) error {
	fs, _ := filepath.Glob(filepath.Join(m.Dir, "pending-*.json"))
	var errs []error
	for _, f := range fs {
		var p pending
		b, err := os.ReadFile(f)
		if err == nil {
			err = json.Unmarshal(b, &p)
		}
		if err != nil || m.check(p.Pool, p.Sub) != nil || m.writable(p.Pool) != nil {
			if err != nil {
				errs = append(errs, err)
			}
			continue // the pool may come back
		}
		p.file = f
		m.log().Warn("a restore was cut off, putting things in order", "pool", p.Pool, "subvolume", p.Sub, "path", p.Path)
		if p.Kind == "subvolume" {
			err = m.settleSubvolume(ctx, &p)
		} else {
			_, err = m.settleFile(ctx, &p)
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("after a restore that was cut off: %w", err))
		}
	}
	return errors.Join(errs...)
}

// exchange two names in one folder in one step.
func exchange(r *os.Root, a, b string) error {
	if path.Dir(a) != path.Dir(b) {
		return errors.New("exchange: two folders")
	}
	d, err := r.Open(path.Dir(a))
	if err != nil {
		return err
	}
	defer d.Close()
	if err := unix.Renameat2(int(d.Fd()), path.Base(a), int(d.Fd()), path.Base(b), unix.RENAME_EXCHANGE); err != nil {
		return fmt.Errorf("swap %s and %s: %w", a, b, err)
	}
	return nil
}

func inode(fi fs.FileInfo) string {
	if st, ok := fi.Sys().(*syscall.Stat_t); ok {
		return fmt.Sprint(st.Ino)
	}
	return ""
}

// settleFile ends a replacement of a file or a folder. Tmp is either the
// copy that did not get its place (it goes) or what was replaced: then what
// the version made just before has goes too, and the rest, written between
// that version and the swap, gets a name of its own, which is returned.
func (m *Manager) settleFile(ctx context.Context, p *pending) (kept string, err error) {
	live, err := os.OpenRoot(filepath.Join(m.pool(p.Pool), p.Sub))
	if err != nil {
		return "", err
	}
	defer live.Close()
	fi, err := live.Lstat(p.Tmp)
	if errors.Is(err, fs.ErrNotExist) {
		p.done()
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if p.Saved == "" || p.Fresh == "" || inode(fi) == p.Fresh {
		if err := live.RemoveAll(p.Tmp); err != nil {
			return "", err
		}
		p.done()
		return "", nil
	}
	saved, err := os.OpenRoot(m.PathOf(p.Pool, p.Sub, p.Saved))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return "", err
	}
	left := true // the version is gone: everything stays
	if err == nil {
		defer saved.Close()
		if left, err = strip(ctx, live, p.Tmp, saved, p.Path); err != nil {
			return "", err
		}
	}
	if left {
		kept = named(p.Path, fi.IsDir(), "kept", m.now(), func(x string) bool { _, err := live.Lstat(x); return err == nil })
		if err := live.Rename(p.Tmp, kept); err != nil {
			return "", err
		}
		m.log().Warn("written during the restore, kept beside", "pool", p.Pool, "subvolume", p.Sub, "path", kept)
	}
	p.done()
	return kept, nil
}

// strip removes from the tree at p what the version has at q unchanged:
// the same inode, size and time. left: something is only here.
func strip(ctx context.Context, live *os.Root, p string, saved *os.Root, q string) (left bool, err error) {
	if err := ctx.Err(); err != nil {
		return true, err
	}
	fi, err := live.Lstat(p)
	if err != nil {
		return false, err
	}
	was, err := saved.Lstat(q)
	same := err == nil && inode(was) == inode(fi) && was.Mode().Type() == fi.Mode().Type()
	if !fi.IsDir() {
		if !same || was.Size() != fi.Size() || !was.ModTime().Equal(fi.ModTime()) {
			return true, nil
		}
		return false, live.Remove(p)
	}
	names, err := readNames(live, p)
	if err != nil {
		return true, err
	}
	left = !same
	for _, n := range names {
		l, err := strip(ctx, live, path.Join(p, n), saved, path.Join(q, n))
		if err != nil {
			return true, err
		}
		left = left || l
	}
	if left {
		return true, nil
	}
	if err := live.Remove(p); errors.Is(err, syscall.ENOTEMPTY) {
		return true, nil // written this moment
	} else if err != nil {
		return true, err
	}
	return false, nil
}

var uuidLine = regexp.MustCompile(`(?m)^\s*UUID:\s+([0-9a-f-]{36})`)

func (m *Manager) uuid(ctx context.Context, dir string) (string, error) {
	out, err := m.run(ctx, "btrfs", "subvolume", "show", dir)
	if err != nil {
		return "", err
	}
	u := uuidLine.FindStringSubmatch(out)
	if u == nil {
		return "", fmt.Errorf("no UUID of %s", dir)
	}
	return u[1], nil
}

// settleSubvolume ends putting a whole folder back after a cut: the copy
// that did not get its place goes; the state before becomes a version first.
func (m *Manager) settleSubvolume(ctx context.Context, p *pending) error {
	tmp := filepath.Join(m.pool(p.Pool), p.Tmp)
	if _, err := os.Lstat(tmp); errors.Is(err, fs.ErrNotExist) {
		p.done()
		return nil
	}
	is, err := m.uuid(ctx, tmp)
	if err != nil {
		return err
	}
	if p.Fresh != "" && is != p.Fresh {
		if _, err := m.create(ctx, p.Pool, p.Sub, tmp, true); err != nil {
			return err
		}
	}
	if _, err := m.run(ctx, "btrfs", "subvolume", "delete", tmp); err != nil {
		return err
	}
	p.done()
	return nil
}

// maxName is the longest file name, in bytes.
const maxName = 255

// Fit appends tail to a file name, shortened between two characters so that
// the whole is still a name.
func Fit(name, tail string) string {
	for n := maxName - len(tail); len(name) > n && n > 0; {
		for n > 0 && name[n]&0xC0 == 0x80 {
			n--
		}
		name = strings.TrimRight(name[:n], " ")
	}
	return name + tail
}

// named is p with word and a time in its name, one that is not taken.
func named(p string, dir bool, word string, t time.Time, taken func(string) bool) string {
	folder, base := path.Split(p)
	ext := path.Ext(base)
	if dir || ext == base || len(ext) > 32 {
		ext = ""
	}
	base = strings.TrimSuffix(base, ext)
	if word != "" {
		word += " "
	}
	at := " (" + word + t.Local().Format("2006-01-02 15-04")
	to := folder + Fit(base, at+")"+ext)
	for i := 2; taken(to); i++ {
		to = folder + Fit(base, fmt.Sprintf("%s, %d)%s", at, i, ext))
	}
	return to
}
