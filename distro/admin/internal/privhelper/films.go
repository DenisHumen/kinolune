// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path/filepath"

	"golang.org/x/sys/unix"

	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// OpFilmsFolder makes the folder of the first library (DIST-048): Library.Title
// on the storage Library.Pool, or on the system disk when that is empty. The
// answer has it in Library.To, below the media folder.
//
// The media folder itself is on the system disk, and a film put beside the
// storages would fill it unprotected. So with a storage nobody writes there,
// unless somebody already keeps something in it.
const OpFilmsFolder = "films_folder"

func (h *Helper) filmsFolder(ctx context.Context, req Request) (Response, error) {
	if req.Library == nil {
		return Response{}, fail(CodeBadRequest, "library missing")
	}
	pool, name := req.Library.Pool, req.Library.Title
	if err := files.ValidName(name); err != nil {
		return Response{}, fail(CodeBadRequest, "name")
	}
	if pool != "" {
		if !filepath.IsLocal(pool) || filepath.Base(pool) != pool || pool == "." {
			return Response{}, fail(CodeBadRequest, "pool")
		}
		if _, _, mounted := h.usage(filepath.Join(h.Storage.Media, pool)); !mounted {
			return Response{}, fail(CodeConflict, "pool_away")
		}
	}
	err := h.locked(func() error {
		if err := h.openTop(pool == "" || h.topInUse()); err != nil {
			return err
		}
		return makeLike(filepath.Join(h.Storage.Media, pool), name)
	})
	if err != nil {
		return Response{}, err
	}
	return Response{OK: true, LibraryMove: &LibraryMove{To: filepath.Join(pool, name)}}, nil
}

// topInUse: there is more in the media folder than the storages and the trash.
func (h *Helper) topInUse() bool {
	all, err := os.ReadDir(h.Storage.Media)
	if err != nil {
		return true
	}
	for _, e := range all {
		if e.Name() == samba.Trash {
			continue
		}
		if !e.IsDir() {
			return true
		}
		// A storage that is away leaves an empty folder.
		if _, _, mounted := h.usage(filepath.Join(h.Storage.Media, e.Name())); !mounted {
			if in, err := os.ReadDir(filepath.Join(h.Storage.Media, e.Name())); err != nil || len(in) > 0 {
				return true
			}
		}
	}
	return false
}

// openTop lets the group write in the media folder, or not.
func (h *Helper) openTop(open bool) error {
	fi, err := os.Stat(h.Storage.Media)
	if err != nil {
		return err
	}
	perm := fi.Mode().Perm() &^ 0o020
	if open {
		perm |= 0o020
	}
	if perm == fi.Mode().Perm() {
		return nil
	}
	return os.Chmod(h.Storage.Media, perm|fs.ModeSetgid)
}

// makeLike makes dir/name for everybody of the group, or takes the folder that
// is there. People write in dir: a link of theirs is not followed.
func makeLike(dir, name string) error {
	at := filepath.Join(dir, name)
	err := os.Mkdir(at, 0o775)
	if errors.Is(err, fs.ErrExist) {
		if fi, err := os.Lstat(at); err != nil || !fi.IsDir() {
			return fail(CodeConflict, "name_taken")
		}
		return nil
	}
	if err != nil {
		return err
	}
	f, err := os.OpenFile(at, os.O_RDONLY|unix.O_DIRECTORY|unix.O_NOFOLLOW, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	// The group comes from the folder above (setgid), the umask is undone.
	return f.Chmod(0o775 | fs.ModeSetgid)
}
