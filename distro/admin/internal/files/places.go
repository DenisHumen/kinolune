// SPDX-License-Identifier: MPL-2.0

// Package files is the file manager of the web admin (DIST-049): the shared
// folders and the personal folder of one person, with the rights they have
// over Samba. Everything here runs as that person, in a process of its own
// (cmd/alpha-admin-files), and a path never leaves the folder it is in:
// os.Root refuses "..", links that lead out, and races between the two.
package files

import (
	"errors"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Kinds of a Place.
const (
	KindMedia  = "media"
	KindHome   = "home"
	KindFolder = "folder"
)

// Place is a folder a person sees at the top.
type Place struct {
	ID    string `json:"id"`
	Kind  string `json:"kind"`
	Name  string `json:"name,omitempty"`
	Write bool   `json:"write"`
	// Trash: what is deleted stays for a month.
	Trash bool `json:"trash"`
	// Versions: older versions of its files can be looked at.
	Versions bool `json:"versions"`
	// TopClosed: nobody writes beside the storages, only in them.
	TopClosed bool `json:"top_closed,omitempty"`
	// Moving to another pool: nobody writes meanwhile.
	Moving bool `json:"moving,omitempty"`

	path      string
	file, dir fs.FileMode
	pool, sub string // of a folder on a pool
}

// Places of a NAS user, by the same settings Samba has.
func Places(s samba.Settings, user string) []Place {
	top, err := os.Stat(samba.MediaDir)
	return append([]Place{
		{ID: "home", Kind: KindHome, Write: true, Trash: true, path: filepath.Join(samba.UsersDir, user), file: 0o600, dir: 0o700},
		{ID: "media", Kind: KindMedia, Write: true, Trash: true, Versions: true, TopClosed: err == nil && top.Mode().Perm()&0o020 == 0, path: samba.MediaDir, file: 0o664, dir: 0o775 | fs.ModeSetgid},
	}, PlacesUnder(samba.PoolsDir, s, user)...)
}

// PlacesUnder are the folders people made, on the pools in a directory.
func PlacesUnder(pools string, s samba.Settings, user string) []Place {
	var out []Place
	for _, f := range s.Folders {
		may := f.Everyone
		if own, ok := f.People[user]; ok {
			may = own
		}
		if may != samba.Read && may != samba.Write {
			continue
		}
		out = append(out, Place{ID: f.ID, Kind: KindFolder, Name: f.Name, Write: may == samba.Write && !f.MoveClosed, Moving: f.MoveTo != "",
			Trash: f.Trash, Versions: f.Versions, path: f.Path(pools), file: 0o660, dir: 0o770 | fs.ModeSetgid,
			pool: filepath.Join(pools, f.Pool), sub: f.Dir})
	}
	return out
}

// Errors people get.
var (
	ErrPath     = errors.New("no such path")
	ErrReadOnly = errors.New("read only")
	ErrExists   = errors.New("already exists")
	ErrName     = errors.New("such a name is not possible")
	ErrNoRoom   = errors.New("no room")
	ErrBusy     = errors.New("busy")
	ErrInside   = errors.New("a folder cannot go into itself")
	ErrHolds    = errors.New("the folder to replace holds what should replace it")
	ErrLeft     = errors.New("a part of it stayed where it was")
	ErrOffset   = errors.New("continue from another place")
	ErrGone     = errors.New("the folder is away")
)

const (
	uploadPrefix = ".kinolune-upload-"
	copyPrefix   = ".kinolune-copy-"
)

// ours are names of the system, which nobody sees or uses.
func ours(name string) bool {
	return name == samba.Trash || name == ".snapshots" || strings.HasPrefix(name, ".kinolune-")
}

// ValidName of a new file or folder. Names that Windows cannot open are
// refused: the same folder is seen from there.
func ValidName(name string) error {
	if name == "" || name == "." || name == ".." || len(name) > 255 || !utf8.ValidString(name) || ours(name) ||
		strings.ContainsAny(name, "/\\:*?\"<>|") || strings.HasSuffix(name, ".") || strings.TrimSpace(name) != name {
		return ErrName
	}
	for _, r := range name {
		if r < 0x20 || r == 0x7f {
			return ErrName
		}
	}
	return nil
}

// clean path inside a place; "." is the place itself.
func clean(p string) (string, error) {
	p = strings.Trim(p, "/")
	if p == "" {
		return ".", nil
	}
	if !fs.ValidPath(p) || strings.ContainsRune(p, 0) || len(p) > 4096 {
		return "", ErrPath
	}
	for _, n := range strings.Split(p, "/") {
		if ours(n) {
			return "", ErrPath
		}
	}
	return p, nil
}

// FS is one place, opened for a person.
type FS struct {
	Place
	User string
	root *os.Root
}

// Open the place. Called when the process is the person already.
func Open(p Place, user string) (*FS, error) {
	root, err := os.OpenRoot(p.path)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil, ErrGone
		}
		return nil, err
	}
	return &FS{Place: p, User: user, root: root}, nil
}

// Close it.
func (f *FS) Close() { f.root.Close() }

// trashOf is the trash of this person for a file: on the same file system, at
// the top of it, so that a deletion is a rename. rel is the path from there.
func (f *FS) trashOf(p string) (trash, rel string, err error) {
	top, err := f.topOf(p)
	if err != nil {
		return "", "", err
	}
	rel = p
	if top != "." {
		rel = strings.TrimPrefix(p, top+"/")
	}
	return path.Join(top, samba.Trash, f.User), rel, nil
}

// topOf the file system p is on, inside the place.
func (f *FS) topOf(p string) (string, error) {
	top := path.Dir(p)
	fi, err := f.root.Stat(top)
	for errors.Is(err, fs.ErrNotExist) && top != "." { // folders yet to be made
		top = path.Dir(top)
		fi, err = f.root.Stat(top)
	}
	if err != nil {
		return "", err
	}
	dev := device(fi)
	for top != "." {
		up := path.Dir(top)
		fi, err := f.root.Stat(up)
		if err != nil {
			return "", err
		}
		if device(fi) != dev {
			break
		}
		top = up
	}
	return top, nil
}

// work is where the person's unfinished files for p are: in their part of the
// trash, which nobody else sees and which is tidied every day.
func (f *FS) work(p string) (string, error) {
	t, _, err := f.trashOf(p)
	if err == nil {
		err = f.private(t)
	}
	return t, err
}

// Prepare makes the shared folder of the trash for a change of p, closed to
// nobody of the group but with a folder of their own for each. Called as root,
// before the process becomes the person: made by one of them it would be
// theirs.
func (f *FS) Prepare(p string, gid int) error {
	if f.Kind == KindHome {
		return nil // all of it is theirs
	}
	p, err := clean(p)
	if err != nil || p == "." {
		return ErrPath
	}
	top, err := f.topOf(p)
	if err != nil {
		return err
	}
	at := path.Join(top, samba.Trash)
	if fi, err := f.root.Lstat(at); err == nil {
		if !fi.IsDir() {
			return ErrName
		}
		return nil
	}
	if err := f.root.Mkdir(at, 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return err
	}
	d, err := f.root.Open(at)
	if err != nil {
		return err
	}
	defer d.Close()
	// The one just made, not something put there since.
	if fi, err := d.Stat(); err != nil || owner(fi) != os.Geteuid() {
		return errors.Join(ErrBusy, err)
	}
	return errors.Join(d.Chown(-1, gid), d.Chmod(0o770|fs.ModeSetgid))
}
