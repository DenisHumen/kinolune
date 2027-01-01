// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"os"
	"testing"
)

func TestFilmsFolder(t *testing.T) {
	h, _, _ := folderHelper(t)
	media := h.Storage.Media
	must(t, os.MkdirAll(media+"/tank", 0o755))
	must(t, os.Mkdir(media+"/.trash", 0o770))
	must(t, os.Mkdir(media+"/away", 0o755)) // a storage that is not connected
	must(t, os.Chmod(media, 0o775|os.ModeSetgid))
	ask := func(pool, name string) (string, error) {
		resp, err := h.Handle(ctx, Request{Op: OpFilmsFolder, Library: &LibraryMove{Pool: pool, Title: name}})
		if err != nil {
			return "", err
		}
		return resp.LibraryMove.To, nil
	}
	mode := func(at string) os.FileMode {
		t.Helper()
		fi, err := os.Stat(at)
		must(t, err)
		return fi.Mode()
	}
	for _, x := range [][2]string{{"../units", "Films"}, {"tank", "../x"}, {"tank", ".snapshots"}, {"tank", ""}, {".", "Films"}} {
		if _, err := ask(x[0], x[1]); code(err) != CodeBadRequest {
			t.Errorf("%q: %v", x, err)
		}
	}
	if _, err := ask("away", "Films"); code(err) != CodeConflict {
		t.Error("a storage that is away:", err)
	}
	for range 2 { // the second time it is there
		at, err := ask("tank", "Фильмы")
		must(t, err)
		if at != "tank/Фильмы" || mode(media+"/"+at) != os.ModeDir|os.ModeSetgid|0o775 {
			t.Error(at, mode(media+"/"+at))
		}
	}
	if mode(media).Perm() != 0o755 || mode(media)&os.ModeSetgid == 0 {
		t.Error("a film can still be put beside the storages:", mode(media))
	}
	must(t, os.Symlink("/", media+"/tank/Link"))
	if _, err := ask("tank", "Link"); code(err) != CodeConflict {
		t.Error("a link:", err)
	}
	// Somebody has films beside the storages: they can still be changed.
	must(t, os.WriteFile(media+"/old.mkv", nil, 0o664))
	_, err := ask("tank", "Фильмы")
	must(t, err)
	if mode(media).Perm() != 0o775 {
		t.Error("closed with films in it:", mode(media))
	}
	must(t, os.Remove(media+"/old.mkv"))
	must(t, os.Chmod(media, 0o755|os.ModeSetgid))
	if at, err := ask("", "Films"); err != nil || at != "Films" || mode(media).Perm() != 0o775 {
		t.Error("without a storage:", at, err, mode(media))
	}
}
