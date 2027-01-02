// SPDX-License-Identifier: MPL-2.0

package server

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

func TestDiskActions(t *testing.T) {
	e := newEnv(t)
	f := &fakeAccounts{}
	e.srv.Storage = f
	dir := t.TempDir()
	e.srv.Tasks = &tasks.Store{Dir: dir, Live: filepath.Join(dir, "live")}
	if err := os.Mkdir(e.srv.Tasks.Live, 0o700); err != nil {
		t.Fatal(err)
	}
	e.srv.DiskSettings = filepath.Join(dir, "disks.json")
	if err := os.WriteFile(e.srv.DiskSettings, []byte(`{"bays":{"by-path/pci-0000:00:17.0-ata-3":4},"spares":["by-id/wwn-0x50014ee2b1"]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	a, err := e.srv.Tasks.Begin(tasks.Task{Kind: "disk_check_full", Object: "WD40EFRX …XXXX", Disk: "by-id/wwn-0x50014ee2b1"})
	if err != nil {
		t.Fatal(err)
	}
	defer a.End(tasks.OK, "") //nolint:errcheck // it runs while the pages ask
	a.Progress(0.4)
	z, err := e.srv.Tasks.Begin(tasks.Task{Kind: "disk_erase", Object: "WD40EFRX …XXXX", Disk: "by-id/wwn-0x50014ee2b1", CanStop: true})
	if err != nil {
		t.Fatal(err)
	}
	defer z.End(tasks.OK, "") //nolint:errcheck // the same
	c := e.admin()
	r := c.do("GET", "/api/v1/disks", nil)
	want(t, r, 200, "")
	seen := 0
	for _, x := range r.body["drives"].([]any) {
		d := x.(map[string]any)
		if d["id"] != "WDC-WD40EFRX-W1" {
			if d["has_bay"] != false || d["check"] != nil || d["erase"] != nil || d["spare"] != false {
				t.Errorf("%v", d)
			}
			continue
		}
		seen++
		// It has files: whatever was said of it once, it waits for nothing.
		if k, _ := d["check"].(map[string]any); d["bay"] != 4.0 || d["has_bay"] != true || d["spare"] != false || k["state"] != "running" || k["progress"] != 0.4 {
			t.Errorf("%v", d)
		}
		if k, _ := d["erase"].(map[string]any); k["state"] != "running" || k["id"] == d["check"].(map[string]any)["id"] {
			t.Errorf("%v", d)
		}
	}
	if seen != 1 {
		t.Fatal(r.raw)
	}

	id := map[string]any{"id": "WDC-WD40EFRX-W1"}
	with := func(more map[string]any) map[string]any {
		m := map[string]any{"id": id["id"]}
		for k, v := range more {
			m[k] = v
		}
		return m
	}
	last := func() privhelper.Request { f.mu.Lock(); defer f.mu.Unlock(); return f.reqs[len(f.reqs)-1] }
	want(t, c.do("POST", "/api/v1/disks/sda/check", with(map[string]any{"full": true})), 202, "")
	if q := last(); q.Op != privhelper.OpDiskCheck || !q.Full || q.Disks[0] != "/dev/sda" {
		t.Errorf("%+v", q)
	}
	// The history knows it by what is printed on it, as the jobs do, not by sda.
	e.srv.mu.Lock()
	name := e.srv.names["sda"]
	e.srv.mu.Unlock()
	if !strings.Contains(name, "WD40EFRX …") {
		t.Errorf("%q", name)
	}
	// The name of the device is another disk's by now.
	want(t, c.do("POST", "/api/v1/disks/sdb/overwrite", with(map[string]any{"admin_password": "x"})), 404, "not_found")
	want(t, c.do("POST", "/api/v1/disks/sda/erase", with(nil)), 400, "bad_request")
	want(t, c.do("PUT", "/api/v1/disks/sda/spare", with(map[string]any{"on": true})), 400, "bad_request")
	n := len(f.reqs)
	want(t, c.do("POST", "/api/v1/disks/sda/overwrite", with(map[string]any{"admin_password": "correct horse"})), 202, "")
	if q := last(); len(f.reqs) != n+1 || q.Op != privhelper.OpDiskErase || !q.Full || q.Actor == "" {
		t.Errorf("%+v", q)
	}
	want(t, c.do("PUT", "/api/v1/disks/sda/lamp", with(map[string]any{"on": true})), 204, "")
	want(t, c.do("PUT", "/api/v1/disks/sda/spare", with(map[string]any{"on": false})), 204, "")
	want(t, c.do("PUT", "/api/v1/disks/bays", map[string]any{"bays": map[string]int{"WDC-WD40EFRX-W1": 2}}), 204, "")
	if q := last(); q.Bays["/dev/sda"] != 2 {
		t.Errorf("%+v", q)
	}
	want(t, c.do("PUT", "/api/v1/disks/bays", map[string]any{"bays": map[string]int{"none": 2}}), 404, "not_found")
}
