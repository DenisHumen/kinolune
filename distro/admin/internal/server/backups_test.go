// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"context"
	"fmt"
	"log/slog"
	"regexp"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// fakeHelper answers like the helpers of DIST-027 and remembers the request.
type fakeHelper struct {
	last privhelper.Request
	resp privhelper.Response
	err  error
}

func (f *fakeHelper) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	f.last = req
	return f.resp, f.err
}

func TestSnapshotsAPI(t *testing.T) {
	e := newEnv(t)
	f := &fakeHelper{resp: privhelper.Response{Done: "x", Snapshots: []snapshots.Subvolume{{Pool: "tank", Subvolume: "media"}}, Files: &snapshots.Listing{Path: "a b"}}}
	e.srv.Storage = f
	c := e.admin()
	want(t, c.do("GET", "/api/v1/snapshots", nil), 200, "")
	want(t, c.do("POST", "/api/v1/snapshots", map[string]any{"pool": "tank", "subvolume": "media"}), 201, "")
	want(t, c.do("GET", "/api/v1/snapshots/tank/media/20261220T120000Z/files?path=a%20b", nil), 200, "")
	if f.last.Path != "a b" || f.last.Snapshot != "20261220T120000Z" || f.last.Pool != "tank" {
		t.Fatalf("%+v", f.last)
	}
	file := map[string]any{"pool": "tank", "subvolume": "media", "snapshot": "20261220T120000Z", "path": "a"}
	want(t, c.do("POST", "/api/v1/restore/file", file), 200, "")
	// Replacing, putting back and deleting need the password.
	file["replace"] = true
	want(t, c.do("POST", "/api/v1/restore/file", file), 400, "bad_request")
	file["admin_password"] = "pw"
	want(t, c.do("POST", "/api/v1/restore/file", file), 200, "")
	if f.last.Actor != "anna" || f.last.ActorPassword != "pw" || !f.last.Replace {
		t.Fatalf("%+v", f.last)
	}
	for _, r := range [][2]string{
		{"DELETE", "/api/v1/snapshots/tank/media/20261220T120000Z"},
		{"POST", "/api/v1/snapshots/tank/resume"},
		{"POST", "/api/v1/restore/subvolume"},
		{"PUT", "/api/v1/snapshots/tank/media/policy"},
	} {
		want(t, c.do(r[0], r[1], map[string]any{}), 400, "bad_request")
	}
	want(t, c.do("PUT", "/api/v1/snapshots/tank/media/policy", map[string]any{"enabled": true, "daily": 5, "protect": 2, "hourly": 0, "weekly": 0, "admin_password": "pw"}), 204, "")
	if f.last.Policy == nil || f.last.Policy.Daily != 5 {
		t.Fatalf("%+v", f.last)
	}
	f.err = fmt.Errorf("%w: no such snapshot", privhelper.ErrNotFound)
	want(t, c.do("GET", "/api/v1/snapshots/tank/media/x/files", nil), 404, "not_found")
	want(t, e.client().do("GET", "/api/v1/snapshots", nil), 401, "unauthorized")
}

func TestBackupsAPI(t *testing.T) {
	e := newEnv(t)
	var log bytes.Buffer
	e.srv.Log = slog.New(slog.NewTextHandler(&log, nil))
	c := e.admin()
	want(t, c.do("GET", "/api/v1/backups", nil), 503, "unavailable")
	f := &fakeHelper{resp: privhelper.Response{RecoveryKey: "AAAA-BBBB", Backups: &privhelper.BackupState{}, Backup: &backup.View{}}}
	e.srv.Backups = f
	want(t, c.do("GET", "/api/v1/backups", nil), 200, "")
	body := map[string]any{"name": "B2", "kind": "s3", "endpoint": "https://s3.example.com", "bucket": "b", "prefix": "p", "access_key": "AK", "secret_key": "SK",
		"sources": []string{"users"}, "every": "daily", "at": "03:00", "enabled": true}
	want(t, c.do("POST", "/api/v1/backups", body), 400, "bad_request")
	body["admin_password"] = "pw"
	r := c.do("POST", "/api/v1/backups", body)
	want(t, r, 201, "")
	if r.body["recovery_key"] != "AAAA-BBBB" || f.last.Backup.Secret.SecretKey != "SK" || f.last.Backup.Spec.Bucket != "b" {
		t.Fatalf("%s %+v", r.raw, f.last.Backup)
	}
	if !strings.Contains(log.String(), "backup_create") || strings.Contains(log.String(), "AAAA-BBBB") || strings.Contains(log.String(), "SK") {
		t.Fatal("a secret is in the log")
	}
	want(t, c.do("POST", "/api/v1/backups/abc/run", nil), 202, "")
	want(t, c.do("POST", "/api/v1/backups/abc/stop", nil), 202, "")
	if f.last.Op != privhelper.OpBackupStop || f.last.Backup.ID != "abc" {
		t.Fatalf("%+v", f.last)
	}
	want(t, c.do("POST", "/api/v1/backups/abc/confirm", map[string]any{"group": "BBBB"}), 204, "")
	if f.last.Backup.ID != "abc" || f.last.Backup.Key != "BBBB" {
		t.Fatalf("%+v", f.last.Backup)
	}
	for _, r := range [][2]string{{"DELETE", "/api/v1/backups/abc"}, {"PUT", "/api/v1/backups/abc"}, {"POST", "/api/v1/backups/abc/recovery-key"}, {"POST", "/api/v1/backups/connect"}, {"POST", "/api/v1/restore/backup"}} {
		want(t, c.do(r[0], r[1], map[string]any{}), 400, "bad_request")
	}
	// Another NAS: first its key, then a password that is not logged.
	f.resp.Host = &backup.OtherHost{Fingerprint: "SHA256:x"}
	if r := c.do("POST", "/api/v1/backups/host", map[string]any{"host": "nas.lan", "port": 2222}); r.body["fingerprint"] != "SHA256:x" || f.last.Backup.Port != 2222 {
		t.Fatalf("%s %+v", r.raw, f.last.Backup)
	}
	want(t, c.do("POST", "/api/v1/backups", map[string]any{"name": "N", "kind": "sftp", "host": "nas.lan", "user": "u", "path": "p", "password": "hidden-one", "admin_password": "pw"}), 201, "")
	if f.last.Backup.Secret.Password != "hidden-one" || f.last.Backup.Spec.Host != "nas.lan" || strings.Contains(log.String(), "hidden-one") {
		t.Fatalf("%+v", f.last.Backup)
	}
	// Why the place refused reaches the page as a code.
	f.err = fmt.Errorf("%w: auth: the key may not write", privhelper.ErrPlace)
	r = c.do("POST", "/api/v1/backups", body)
	want(t, r, 502, "backup_auth")
	if r.body["message"] != "the key may not write" {
		t.Fatalf("%s", r.raw)
	}
}

func TestBackupDisks(t *testing.T) {
	rep := system.DiskReport{Drives: []system.Drive{
		{ID: "sys", System: true, Blocks: []system.Block{{UUID: "a", FSType: "ext4"}}},
		{ID: "pool", Blocks: []system.Block{{UUID: "p", FSType: "btrfs"}}},
		{ID: "usb", Model: "Stick", Removable: true, Size: 8 << 30, Devices: []string{"/dev/sdc"}, Blocks: []system.Block{{UUID: "u", FSType: "exfat"}, {UUID: "x", FSType: "swap"}, {UUID: "r", FSType: "ext4", ReadOnly: true}}},
	}}
	pools, taken := []storage.Pool{{Name: "tank", UUID: "p"}}, map[string]bool{"p": true}
	got := backupDisksOf(rep, pools)
	if len(got) != 1 || got[0].UUID != "u" || !got[0].Removable {
		t.Fatalf("%+v", got)
	}
	if free := freeDrives(rep, taken, true); len(free) != 1 || free[0].ID != "usb" || len(candidates(rep, taken)) != 0 {
		t.Fatalf("%+v", free)
	}
	// The disk of a backup is not free; one with somebody's copies is marked.
	rep.Drives[2].Blocks[0].Label = storage.CopiesLabel
	if free := freeDrives(rep, taken, true); len(free) != 1 || !free[0].Copies || free[0].Labels[0] != storage.CopiesLabel {
		t.Fatalf("%+v", free)
	}
	taken["u"] = true
	if free := freeDrives(rep, taken, true); len(free) != 0 {
		t.Fatalf("%+v", free)
	}
}

// Every route is described.
func TestOpenAPICoversBackups(t *testing.T) {
	doc := string(OpenAPI())
	for _, p := range []string{
		"/api/v1/snapshots", "/api/v1/snapshots/{pool}/{subvolume}/policy", "/api/v1/snapshots/{pool}/resume",
		"/api/v1/snapshots/{pool}/{subvolume}/{id}", "/api/v1/snapshots/{pool}/{subvolume}/{id}/files",
		"/api/v1/restore/file", "/api/v1/restore/subvolume", "/api/v1/restore/backup", "/api/v1/backups",
		"/api/v1/backups/disks", "/api/v1/backups/disks/format", "/api/v1/backups/disks/scan", "/api/v1/backups/host", "/api/v1/backups/connect",
		"/api/v1/backups/{id}", "/api/v1/backups/{id}/confirm", "/api/v1/backups/{id}/run", "/api/v1/backups/{id}/stop", "/api/v1/backups/{id}/recovery-key",
		"/api/v1/backups/{id}/copies/{copy}",
	} {
		if !regexp.MustCompile(`(?m)^  ` + regexp.QuoteMeta(p) + `:$`).MatchString(doc) {
			t.Errorf("openapi.yaml lacks %s", p)
		}
	}
}
