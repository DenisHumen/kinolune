// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// The list of folders comes from a disk that may have been anywhere.
func TestFoldersOfPool(t *testing.T) {
	h, _, _ := folderHelper(t)
	mine := makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Read})
	for _, d := range []string{"Docs", "Photos"} {
		must(t, os.MkdirAll(filepath.Join(h.Storage.Pools, "new/shares", d), 0o770))
	}
	must(t, os.Symlink("/etc", filepath.Join(h.Storage.Pools, "new/shares/link")))
	brought := []samba.Folder{
		{ID: mine.ID, Dir: "Docs", Name: "Docs", Pool: "old", Everyone: samba.Write, People: map[string]string{"anna": samba.Write, "carla": samba.Read}},
		{ID: "../x", Dir: "Photos", Name: "Photos", Pool: "tank", Everyone: samba.Read},
		{ID: "a", Dir: "../../etc", Name: "Etc", Everyone: samba.Write},
		{ID: "b", Dir: "link", Name: "Link", Everyone: samba.Write},
		{ID: "c", Dir: "gone", Name: "Gone", Everyone: samba.Write},
		{ID: "d", Dir: "Photos", Name: "a]\n[x", Everyone: samba.Write},
	}
	must(t, h.locked(func() error { return h.foldersOfPool(ctx, "new", brought, false) }))
	s, err := samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if len(s.Folders) != 3 {
		t.Fatalf("%+v", s.Folders)
	}
	for _, f := range s.Folders[1:] {
		if f.Pool != "new" || f.Everyone != samba.None || len(f.People) != 0 || !samba.ValidFolderID(f.ID) || f.ID == mine.ID {
			t.Errorf("from another computer: %+v", f)
		}
	}
	if s.Folders[1].Name != "Docs 2" {
		t.Errorf("name: %+v", s.Folders[1])
	}

	// Back at home: as they were, without people who are gone.
	s.Folders = s.Folders[:1]
	must(t, samba.SaveSettings(h.Paths.Settings, s))
	must(t, h.locked(func() error { return h.foldersOfPool(ctx, "new", brought[:1], true) }))
	s, err = samba.LoadSettings(h.Paths.Settings)
	must(t, err)
	if f := s.Folders[1]; f.Everyone != samba.Write || len(f.People) != 1 || f.People["anna"] != samba.Write {
		t.Errorf("at home: %+v", f)
	}
}

func TestPoolOpsRefuse(t *testing.T) {
	h, _, _ := folderHelper(t)
	for _, c := range []struct {
		req  Request
		code string
	}{
		{Request{Op: OpPoolErase, Pool: "../tank"}, CodeBadRequest},
		{Request{Op: OpPoolErase, Pool: "nope"}, CodeNotFound},
		{Request{Op: OpPoolErase, Pool: "tank"}, CodeDenied},
		{Request{Op: OpPoolDetach, Pool: "tank"}, CodeDenied},
		{Request{Op: OpPoolChange, Pool: "tank", Goal: "mirror"}, CodeDenied},
		{Request{Op: OpPoolAttach, Pool: "tank", UUID: "1"}, CodeConflict},
		{Request{Op: OpPoolTitle, Pool: "tank", Title: "a\nb"}, CodeBadRequest},
		{Request{Op: OpPoolPlan, Pool: "tank", Goal: "raid0"}, CodeBadRequest},
	} {
		if _, err := h.Handle(ctx, c.req); code(err) != c.code {
			t.Errorf("%+v: %v", c.req, err)
		}
	}
	must(t, os.WriteFile(filepath.Join(h.Storage.Pools, "tank/shares/a"), []byte("12345"), 0o644))
	makeFolder(t, h, samba.Folder{Name: "Docs", Pool: "tank", Everyone: samba.Read})
	r, err := h.Handle(ctx, Request{Op: OpPoolContents, Pool: "tank"})
	must(t, err)
	if c := r.Contents; c.Away || len(c.Folders) != 1 || c.Shares.Files != 1 || c.Shares.Bytes != 5 || c.Shares.Names[0] != "Docs" {
		t.Errorf("%+v", r.Contents)
	}
}
