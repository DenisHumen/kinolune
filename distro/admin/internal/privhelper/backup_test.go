// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// What deletes, replaces or sends copies elsewhere is refused without the
// administrator's password, before anything else is looked at.
func TestBackupOpsNeedPassword(t *testing.T) {
	d := t.TempDir()
	run := &fakeRunner{}
	p := storage.Paths{Units: d, Pools: d + "/pools", Media: d + "/media", Work: d + "/work"}
	s := &snapshots.Manager{Run: run, Paths: p, Dir: d + "/state"}
	h := &Helper{Auth: fakeAuth{"anna": {User: "anna", UID: 1000, Groups: []string{"wheel"}}, "boris": {User: "boris", UID: 1001, Groups: []string{"boris"}}},
		Run: run, AdminGroups: []string{"wheel"}, MinUID: 1000, Storage: p, Snapshots: s, Backups: backup.New(run, s, s.Notices, nil)}
	h.Backups.Dir, h.Backups.RunDir, h.Backups.Cache = d+"/state", d+"/run", d+"/cache"
	guarded := []string{OpSnapshotDelete, OpSnapshotPolicy, OpSnapshotResume, OpSnapshotRollback, OpBackupFormat,
		OpBackupCreate, OpBackupConnect, OpBackupChange, OpBackupDelete, OpBackupRenew, OpBackupRestore}
	for _, op := range append(guarded, OpSnapshotRestore) {
		for _, req := range []Request{{}, {Actor: "anna", ActorPassword: "wrong"}, {Actor: "boris", ActorPassword: goodPW}} {
			req.Op, req.Replace = op, true
			if _, err := h.Handle(ctx, req); code(err) != CodeDenied {
				t.Errorf("%s by %q: %v", op, req.Actor, err)
			}
		}
	}
	if len(run.calls) != 0 {
		t.Fatalf("something ran: %v", run.calls)
	}
	// With it the request itself is checked.
	for _, op := range guarded {
		if _, err := h.Handle(ctx, Request{Op: op, Actor: "anna", ActorPassword: goodPW, Pool: "../x"}); err == nil {
			t.Errorf("%s: an empty request passed", op)
		}
	}
	// The rest answers without a password.
	if resp, err := h.Handle(ctx, Request{Op: OpBackups}); err != nil || resp.Backups == nil {
		t.Fatalf("%v", err)
	}
	if _, err := h.Handle(ctx, Request{Op: OpSnapshotFiles, Pool: "tank", SnapshotRef: SnapshotRef{Subvolume: "media", Snapshot: "x"}}); code(err) != CodeNotFound {
		t.Fatalf("%v", err)
	}
}

// Each helper does its own operations only.
func TestHelpersAreApart(t *testing.T) {
	all := slices.Concat(StorageOps, SnapshotOps, FolderOps, BackupOps)
	seen := map[string]bool{}
	for _, op := range all {
		if seen[op] {
			t.Errorf("%s belongs to two helpers", op)
		}
		seen[op] = true
	}
	h := &Helper{Only: BackupOps, Auth: fakeAuth{}}
	if _, err := h.Handle(ctx, Request{Op: OpSnapshots}); code(err) != CodeBadRequest {
		t.Fatalf("%v", err)
	}
}

func TestPlaceError(t *testing.T) {
	err := coded(&backup.ResticError{Exit: 1, Text: "Access Denied"})
	if code(err) != CodePlace || err.Error() != "place: auth: restic: Access Denied (exit 1)" {
		t.Fatalf("%v", err)
	}
	if code(coded(backup.ErrExists)) != CodeConflict {
		t.Fatal("exists")
	}
}

// The disk of a backup is mounted only during a copy and looks free: erasing
// it, for copies or for a pool, is refused here whatever the daemon says; one
// with the copies of another NAS goes only when that was said.
func TestDisksWithCopies(t *testing.T) {
	d := t.TempDir()
	lsblk := func(uuid, label string) *fakeRunner {
		return &fakeRunner{out: map[string]string{
			"lsblk": `{"blockdevices":[{"path":"/dev/null","type":"disk","size":99999999999,"uuid":"` + uuid + `","label":"` + label + `","mountpoints":[null]}]}`,
			"blkid": "new-uuid"}}
	}
	p := storage.Paths{Units: d, Pools: d + "/pools", Media: d + "/media", Work: d + "/work"}
	if err := os.MkdirAll(d+"/state/targets", 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(d+"/state/targets/aaaaaaaaaa.json", []byte(`{"id":"aaaaaaaaaa","name":"Safe","kind":"usb","disk":"backup-uuid"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		uuid, label string
		erase, ok   bool
	}{
		{"backup-uuid", "", true, false},
		{"other", storage.CopiesLabel, false, false},
		{"other", storage.CopiesLabel, true, true},
		{"other", "films", false, true},
	} {
		run := lsblk(c.uuid, c.label)
		s := &snapshots.Manager{Run: run, Paths: p, Dir: d + "/state"}
		h := &Helper{Auth: fakeAuth{"anna": {User: "anna", UID: 1000, Groups: []string{"wheel"}}}, Run: run,
			AdminGroups: []string{"wheel"}, MinUID: 1000, Storage: p, Snapshots: s, Backups: backup.New(run, s, s.Notices, nil)}
		h.Backups.Dir = d + "/state"
		req := Request{Actor: "anna", ActorPassword: goodPW, Disks: []string{"/dev/null"}, EraseCopies: c.erase, Pool: "tank", Goal: storage.GoalMaxSpace}
		req.Op = OpBackupFormat
		if _, err := h.Handle(ctx, req); (err == nil) != c.ok || !c.ok && code(err) != CodeConflict {
			t.Errorf("%+v: format: %v", c, err)
		}
		if c.ok {
			continue
		}
		req.Op = OpPoolCreate
		if _, err := h.Handle(ctx, req); code(err) != CodeConflict {
			t.Errorf("%+v: pool: %v", c, err)
		}
		for _, argv := range run.argvs() {
			if !strings.HasPrefix(argv, "lsblk") {
				t.Errorf("%+v: ran %s", c, argv)
			}
		}
	}
}
