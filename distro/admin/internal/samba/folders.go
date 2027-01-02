// SPDX-License-Identifier: MPL-2.0

package samba

import (
	"errors"
	"fmt"
	"maps"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// Access to a folder.
const (
	None  = "none"
	Read  = "read"
	Write = "write"
)

// Trash is where deleted files of a folder wait, by user.
const Trash = ".trash"

// FoldersDir is the subvolume of a pool with the folders people made.
const FoldersDir = "shares"

// Folder is a shared folder a person made on a pool (DIST-047). Its files are
// in <pool>/shares/<Dir>.
type Folder struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Pool string `json:"pool"`
	// Dir does not change with the name.
	Dir string `json:"dir"`
	// Everyone is what the NAS users may do; People: what some of them may
	// instead.
	Everyone string            `json:"everyone"`
	People   map[string]string `json:"people,omitempty"`
	// Trash keeps deleted files for a month.
	Trash bool `json:"trash"`
	// Versions shows the "Previous Versions" of the pool in this folder.
	Versions bool `json:"versions"`
	// MoveTo: the pool the files are being copied to, since MoveSince. People
	// work in the folder meanwhile; only for the last look it is closed for
	// writing, and MoveDir is then its place there.
	MoveTo     string     `json:"move_to,omitempty"`
	MoveSince  *time.Time `json:"move_since,omitempty"`
	MoveClosed bool       `json:"move_closed,omitempty"`
	MoveDir    string     `json:"move_dir,omitempty"`
	// Carry: the folder is in its new place, its previous versions are still
	// on their way (DIST-072).
	Carry *Carry `json:"carry,omitempty"`
	// Was: where the folder was (pool/dir), until the containers that were given
	// it know its new place.
	Was string `json:"was,omitempty"`
	// MoveError: why the last move did not happen ("no_room", "failed").
	MoveError string `json:"move_error,omitempty"`
}

// Carry is where the previous versions of a moved folder come from.
type Carry struct {
	Pool string `json:"pool"`
	Dir  string `json:"dir"`
	// Last version of the old pool and Fresh of the new one have the files of
	// the moment of the move.
	Last  string `json:"last"`
	Fresh string `json:"fresh"`
	// Before: versions from this one on are done.
	Before string `json:"before,omitempty"`
}

// Busy: a move of the folder is not over.
func (f Folder) Busy() bool { return f.MoveTo != "" || f.Carry != nil }

// Settled is the folder without a move.
func (f Folder) Settled() Folder {
	f.MoveTo, f.MoveSince, f.MoveClosed, f.MoveDir, f.MoveError, f.Carry = "", nil, false, "", "", nil
	return f
}

// Uses: the folder needs the pool, or will.
func (f Folder) Uses(pool string) bool {
	return f.Pool == pool || f.MoveTo == pool || f.Carry != nil && f.Carry.Pool == pool
}

var idRE = regexp.MustCompile(`^[0-9a-f]{12}$`)

// ValidFolderID is what the server gives out.
func ValidFolderID(id string) bool { return idRE.MatchString(id) }

// Names that Samba or this system uses itself.
var reservedNames = []string{"global", "homes", "printers", "print$", "ipc$", "admin$", "media", "users", "timemachine"}

// ErrName: such a name cannot be a share.
var ErrName = errors.New("a name has letters, digits, spaces, '-' and '_', 40 at most")

// ValidFolderName refuses what would mean something in smb.conf or in a path:
// only letters, digits, single spaces, '-' and '_' are left.
func ValidFolderName(s string) error {
	if !utf8.ValidString(s) || s == "" || utf8.RuneCountInString(s) > 40 || strings.TrimSpace(s) != s || strings.Contains(s, "  ") {
		return ErrName
	}
	for _, r := range s {
		if !unicode.IsLetter(r) && !unicode.IsDigit(r) && r != ' ' && r != '-' && r != '_' {
			return ErrName
		}
	}
	if slices.ContainsFunc(reservedNames, func(x string) bool { return strings.EqualFold(x, s) }) {
		return ErrName
	}
	return nil
}

// Check the access of f; validUser tells whether a name is a NAS user.
func (f Folder) Check(validUser func(string) bool) error {
	if err := ValidFolderName(f.Name); err != nil {
		return err
	}
	if !slices.Contains([]string{None, Read, Write}, f.Everyone) {
		return errors.New("everyone: none, read or write")
	}
	for name, a := range f.People {
		if !slices.Contains([]string{None, Read, Write}, a) || !validUser(name) {
			return fmt.Errorf("no such user or access: %q", name)
		}
	}
	return nil
}

// Path of the files.
func (f Folder) Path(pools string) string {
	return filepath.Join(pools, f.Pool, FoldersDir, f.Dir)
}

func (f Folder) who(access ...string) []string {
	var out []string
	for _, name := range slices.Sorted(maps.Keys(f.People)) {
		if slices.Contains(access, f.People[name]) {
			out = append(out, name)
		}
	}
	return out
}

// render the share.
func (f Folder) render(w func(string, ...any)) {
	w("")
	w("[%s]", f.Name)
	w("    path = %s", f.Path(PoolsDir))
	w("    browseable = yes")
	w("    guest ok = no")
	valid := validUsers()
	if f.Everyone == None {
		// An empty list would let everybody in; "nobody" cannot log in.
		if valid = strings.Join(f.who(Read, Write), " "); valid == "" {
			valid = "nobody"
		}
	} else if out := f.who(None); len(out) > 0 {
		w("    invalid users = %s", strings.Join(out, " "))
	}
	w("    valid users = %s", valid)
	switch readers, writers := f.who(Read), f.who(Write); {
	case f.MoveClosed:
		w("    read only = yes")
	case f.Everyone == Write:
		w("    read only = no")
		if len(readers) > 0 {
			w("    read list = %s", strings.Join(readers, " "))
		}
	default:
		w("    read only = yes")
		if len(writers) > 0 {
			w("    write list = %s", strings.Join(writers, " "))
		}
	}
	w("    force group = %s", UsersGroup)
	w("    create mask = 0660")
	w("    force create mode = 0660")
	w("    directory mask = 2770")
	w("    force directory mode = 2770")
	vfs := "catia fruit streams_xattr"
	if f.Trash {
		vfs = "recycle " + vfs
	}
	if f.Versions {
		vfs = "shadow_copy2 " + vfs
	}
	w("    vfs objects = %s", vfs)
	if f.Trash {
		w("    recycle:repository = %s/%%U", Trash)
		w("    recycle:keeptree = yes")
		w("    recycle:versions = yes")
		w("    recycle:touch = yes")
		w("    recycle:directory_mode = 0700")
		w("    recycle:subdir_mode = 0700")
		w("    recycle:exclude = ~$*, *.tmp, .DS_Store, ._*")
	}
	if f.Versions {
		// The versions of the whole subvolume, outside the folder.
		pool := filepath.Join(PoolsDir, f.Pool)
		w("    shadow:mountpoint = %s", filepath.Join(pool, FoldersDir))
		w("    shadow:snapdir = %s", filepath.Join(pool, "snapshots", FoldersDir))
		w("    shadow:format = %%Y%%m%%dT%%H%%M%%SZ")
		w("    shadow:sort = desc")
	}
	w("    veto files = /.kinolune-restore-*/")
}
