// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// home is a server with things on it, behind all four helpers.
type home struct {
	mu       sync.Mutex
	users    []privhelper.User
	settings samba.Settings
	policies []snapshots.Subvolume
	notify   notify.Settings
	targets  []backup.View
	apps     []apps.View
	machine  privhelper.Machine
	pools    []string
	ops      []string
	fail     string // this op fails
}

func (h *home) Do(_ context.Context, q privhelper.Request) (r privhelper.Response, err error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.ops = append(h.ops, q.Op)
	if q.Op == h.fail {
		return r, fmt.Errorf("%w: broken", privhelper.ErrUnavailable)
	}
	r.OK = true
	switch q.Op {
	case privhelper.OpUsers:
		r.Users = slices.Clone(h.users)
	case privhelper.OpUserCreate:
		if q.ActorPassword != "correct horse" || len(q.Password) < 12 {
			return r, privhelper.ErrDenied
		}
		if q.User == "root" {
			return r, fmt.Errorf("%w: reserved", privhelper.ErrBadRequest)
		}
		h.users = append(h.users, privhelper.User{Name: q.User, FullName: q.FullName, Admin: *q.Admin, NAS: true})
	case privhelper.OpUserDelete:
		h.users = slices.DeleteFunc(h.users, func(u privhelper.User) bool { return u.Name == q.User })
	case privhelper.OpSharingGet:
		s := h.settings
		s.Folders = slices.Clone(s.Folders)
		r.Settings = &s
	case privhelper.OpSharingSet:
		f := h.settings.Folders
		h.settings = *q.Settings
		h.settings.Folders = f
	case privhelper.OpFolderCreate:
		if !slices.Contains(h.pools, q.Folder.Pool) {
			return r, fmt.Errorf("%w: no pool %q", privhelper.ErrNotFound, q.Folder.Pool)
		}
		f := *q.Folder
		f.ID = fmt.Sprintf("%012x", len(h.settings.Folders)+1)
		h.settings.Folders = append(h.settings.Folders, f)
	case privhelper.OpFolderDelete:
		if q.Erase {
			panic("the files are to stay")
		}
		h.settings.Folders = slices.DeleteFunc(h.settings.Folders, func(f samba.Folder) bool { return f.ID == q.Folder.ID })
	case privhelper.OpSnapshots:
		r.Snapshots = slices.Clone(h.policies)
	case privhelper.OpSnapshotPolicy:
		for i := range h.policies {
			if h.policies[i].Pool == q.Pool && h.policies[i].Subvolume == q.Subvolume {
				h.policies[i].Policy = *q.Policy
				return r, nil
			}
		}
		return r, privhelper.ErrNotFound
	case privhelper.OpNotify:
		r.Notify = &privhelper.NotifyState{Settings: h.notify}
	case privhelper.OpNotifySet:
		h.notify = *q.Notify
	case privhelper.OpBackups:
		r.Backups = &privhelper.BackupState{Targets: slices.Clone(h.targets)}
	case privhelper.OpBackupDelete:
		h.targets = slices.DeleteFunc(h.targets, func(t backup.View) bool { return t.ID == q.Backup.ID })
	case privhelper.OpApps:
		r.Apps = &privhelper.AppState{Apps: slices.Clone(h.apps)}
	case privhelper.OpAppRemove:
		if q.Erase {
			panic("the data is to stay")
		}
		h.apps = slices.DeleteFunc(h.apps, func(a apps.View) bool { return a.ID == q.App.ID })
	case privhelper.OpPoolStatus:
		r.Health = map[string]storage.Health{}
		for _, p := range h.pools {
			r.Health[p] = storage.Health{State: "ok"}
		}
	case privhelper.OpMachineSet:
		h.machine = *q.Machine
		fallthrough
	case privhelper.OpMachine:
		m := h.machine
		r.Machine = &m
	}
	return r, nil
}

func (h *home) in(e *env) *home {
	e.srv.Accounts, e.srv.Storage, e.srv.Backups, e.srv.Apps = h, h, h, h
	return h
}

func policies(daily int) []snapshots.Subvolume {
	p := snapshots.DefaultPolicy("photos")
	mine := p
	mine.Daily = daily
	return []snapshots.Subvolume{{Pool: "attic", Subvolume: "photos", Policy: mine, Default: p}, {Pool: "attic", Subvolume: "media", Policy: p, Default: p}}
}

// secrets in every place of the old server that could have one.
var secrets = []string{"topic-of-anna", "hunter2-mail", "S3KEYsecret", "AKIAEXAMPLE", "app-db-pass", "tail-GROUP"}

func oldHome() *home {
	h := &home{
		users: []privhelper.User{{Name: "anna", FullName: "Anna Koval", Admin: true, NAS: true}, {Name: "maksym", FullName: "Максим", NAS: true}, {Name: "svc"}},
		settings: samba.Settings{MediaGuestRead: true, Folders: []samba.Folder{
			{ID: "0123456789ab", Name: "Документы", Pool: "attic", Dir: "Документы", Everyone: "none", People: map[string]string{"maksym": "write"}, Trash: true},
			{ID: "0123456789ac", Name: "Old", Pool: "cellar", Dir: "Old", Everyone: "read"}}},
		policies: policies(30),
		notify:   notify.Settings{Ntfy: "https://ntfy.sh/" + secrets[0], Mail: &notify.Mail{To: "anna@example.com", Host: "smtp.example.com", Port: 465, User: "anna", Password: secrets[1]}},
		machine:  privhelper.Machine{Hostname: "attic-nas", Timezone: "Europe/Kyiv", Language: "uk"},
		pools:    []string{"attic", "cellar"},
	}
	t := backup.View{}
	t.ID, t.Name, t.Kind, t.Every, t.At, t.Endpoint, t.Bucket, t.Tail = "b1", "Cloud of Anna", "s3", "day", "03:00", "https://"+secrets[3]+".example.com", "anna-bucket", secrets[5]
	h.targets = []backup.View{t}
	a := apps.View{App: apps.App{ID: "photos", Title: "Photos of Anna", Pool: "attic", Secrets: []apps.Env{{Name: "DB", Value: secrets[4]}}}}
	h.apps = []apps.View{a}
	return h
}

func clean(t *testing.T, what, raw string) {
	t.Helper()
	for _, s := range secrets {
		if strings.Contains(raw, s) {
			t.Errorf("%s has the secret %q", what, s)
		}
	}
}

func TestMachine(t *testing.T) {
	e := newEnv(t)
	oldHome().in(e)
	c := e.admin()
	for _, r := range []resp{c.do("GET", "/api/v1/machine", nil), c.do("PUT", "/api/v1/machine", map[string]any{"timezone": "Europe/Kyiv"})} {
		want(t, r, http.StatusOK, "")
		now, err := time.Parse(time.RFC3339, fmt.Sprint(r.body["now"]))
		if err != nil || e.srv.now().Sub(now).Abs() > time.Minute || r.body["timezone"] != "Europe/Kyiv" {
			t.Fatalf("%v: %s", err, r.raw)
		}
	}
}

func TestSettingsFileOnAnotherServer(t *testing.T) {
	old := newEnv(t)
	from := oldHome().in(old)
	c := old.admin()
	r := c.do("GET", "/api/v1/settings-file", nil)
	want(t, r, http.StatusOK, "")
	clean(t, "the file", r.raw)
	var file map[string]any
	if err := json.Unmarshal([]byte(r.raw), &file); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(r.raw, `"svc"`) {
		t.Error("an account of the system is in the file")
	}
	// A file with a hole is no file.
	from.fail = privhelper.OpSnapshots
	want(t, c.do("GET", "/api/v1/settings-file", nil), http.StatusServiceUnavailable, "unavailable")

	// A clean machine with one of the two pools.
	e := newEnv(t)
	to := (&home{users: []privhelper.User{{Name: "anna", Admin: true, NAS: true}}, policies: policies(14), pools: []string{"attic"}}).in(e)
	c = e.admin()
	restore := func(f any, pw string) resp {
		return c.do("POST", "/api/v1/settings-file/restore", map[string]any{"admin_password": pw, "file": f})
	}
	want(t, restore(map[string]any{"a": 1}, "correct horse"), http.StatusBadRequest, "not_settings")
	want(t, restore(map[string]any{"kinolune_settings": 2}, "correct horse"), http.StatusBadRequest, "newer")
	n := len(to.ops)
	want(t, restore(file, "wrong"), http.StatusForbidden, "wrong_admin_password")
	if len(to.ops) != n {
		t.Fatal("something was asked for with a wrong password")
	}
	steps := func(r resp) map[string]Step {
		t.Helper()
		want(t, r, http.StatusOK, "")
		var out struct{ Steps []Step }
		if err := json.Unmarshal([]byte(r.raw), &out); err != nil {
			t.Fatal(err)
		}
		m := map[string]Step{}
		for _, s := range out.Steps {
			m[s.Kind+":"+s.Name] = s
		}
		return m
	}
	got := steps(restore(file, "correct horse"))
	for what, state := range map[string]string{"person:anna": "already", "person:maksym": "done", "sharing:": "done", "folder:Документы": "done", "folder:Old": "failed",
		"versions:attic/photos": "done", "notify:": "hand", "notify:anna@example.com": "hand", "ups:": "done", "updates:": "done", "backup:Cloud of Anna": "hand",
		"app:Photos of Anna": "hand", "server:attic-nas": "done"} {
		if got[what].State != state {
			t.Errorf("%s: %+v, not %s", what, got[what], state)
		}
	}
	if got["folder:Old"].Why != "not_found" || len(got["person:maksym"].Password) != 14 {
		t.Errorf("%+v %+v", got["folder:Old"], got["person:maksym"])
	}
	if to.machine.Hostname != "attic-nas" || to.policies[0].Policy.Daily != 30 || !to.settings.MediaGuestRead || to.settings.Folders[0].People["maksym"] != "write" ||
		to.notify.Ntfy != "" || to.notify.Mail != nil {
		t.Errorf("%+v %+v %+v", to.machine, to.settings, to.notify)
	}
	// The other pool comes later; what is here stays.
	to.pools = append(to.pools, "cellar")
	got = steps(restore(file, "correct horse"))
	if got["folder:Old"].State != "done" || got["folder:Документы"].State != "already" || got["person:maksym"].State != "already" || len(to.settings.Folders) != 2 {
		t.Errorf("%+v", got)
	}
	// A file that asks for somebody the system needs: the helper refuses.
	bad := steps(restore(map[string]any{"kinolune_settings": 1, "people": []any{map[string]any{"name": "root", "admin": true}}}, "correct horse"))
	if bad["person:root"].Why != "bad_request" {
		t.Errorf("%+v", bad)
	}
}

func TestReset(t *testing.T) {
	e := newEnv(t)
	h := oldHome().in(e)
	c := e.admin()
	want(t, c.do("POST", "/api/v1/reset", map[string]any{"name": "other", "admin_password": "correct horse"}), http.StatusBadRequest, "wrong_name")
	want(t, c.do("POST", "/api/v1/reset", map[string]any{"name": "kinolune", "admin_password": "wrong"}), http.StatusForbidden, "wrong_admin_password")
	if len(h.apps) != 1 || len(h.users) != 3 {
		t.Fatal("reset without leave")
	}
	r := c.do("POST", "/api/v1/reset", map[string]any{"name": "kinolune", "admin_password": "correct horse"})
	want(t, r, http.StatusOK, "")
	if strings.Contains(r.raw, `"failed"`) {
		t.Error(r.raw)
	}
	if len(h.apps) != 0 || len(h.targets) != 0 || len(h.settings.Folders) != 0 || h.settings.MediaGuestRead || h.notify.Ntfy != "" || h.notify.Mail != nil ||
		h.policies[0].Policy != h.policies[0].Default || len(h.users) != 2 || h.users[0].Name != "anna" || h.machine.Hostname != "attic-nas" {
		t.Errorf("%+v", h)
	}
}

// failing is a system where the media server has fallen, with a talkative journal.
type failing struct{ Services }

func (failing) Units(context.Context) ([]system.UnitStatus, error) {
	return []system.UnitStatus{{Unit: system.Unit{Name: "alpha-media.service"}, ActiveState: "failed", SubState: "failed"}}, nil
}

func (failing) Journal(context.Context, string, int) ([]system.JournalEntry, error) {
	var out []system.JournalEntry
	for _, l := range strings.Split(journalLines, "\n") {
		out = append(out, system.JournalEntry{Time: time.Now(), Priority: 3, Message: l})
	}
	return out, nil
}

func (f failing) Kernel(ctx context.Context) ([]system.JournalEntry, error) {
	out, err := f.Journal(ctx, "", 0)
	for range 3 {
		out = append(out, system.JournalEntry{Time: time.Now(), Priority: 4,
			Message: "mt7921e 0000:02:00.0: Direct firmware load for mediatek/WIFI_RAM_CODE_MT7922_1.bin failed with error -2"})
	}
	return out, err
}

const journalLines = `cannot open /var/srv/media/attic/Anna/Паспорт.pdf: No such file or directory
login of maksym from 192.168.1.23 and fe80::1c2b:3aff:fe4d:5e6f refused
password=hunter2-mail user=Максим token: "S3KEYsecret" {"api_key":"AKIAEXAMPLE","n":5}
Authorization: Bearer app-db-pass
GET https://anna.example.com/x?token=tail-GROUP 500
mail to anna@example.com, disk 52:54:00:12:34:56, serial WD-WX12A3456789ABCD12
folder «Документы» of attic-nas is away on ATTIC; exit code 101`

func TestSupportFileHasNothingPersonal(t *testing.T) {
	e := newEnv(t)
	h := oldHome().in(e)
	e.srv.Services = failing{e.srv.Services}
	e.srv.Info.Hostname = func() (string, error) { return "attic-nas", nil }
	c := e.admin()
	r := c.do("GET", "/api/v1/support-file", nil)
	want(t, r, http.StatusOK, "")
	clean(t, "the file", r.raw)
	low := strings.ToLower(r.raw)
	for _, s := range []string{"anna", "koval", "maksym", "максим", "документы", "паспорт", "attic", "192.168", "fe80", "52:54", "wd-wx", "bucket", "example.com", "cellar"} {
		if strings.Contains(low, s) {
			t.Errorf("%q is in the file: %s", s, r.raw)
		}
	}
	for _, s := range []string{"alpha-media.service", "exit code 101", "No such file or directory", `"people": 3`,
		"0000:02:00.0: Direct firmware load for mediatek/WIFI_RAM_CODE_MT7922_1.bin failed", `"count": 3`, `"hardware"`} {
		if !strings.Contains(r.raw, s) {
			t.Errorf("%q is not in the file: %s", s, r.raw)
		}
	}
	// Who lives here is not known: no journal.
	h.fail = privhelper.OpUsers
	if r = c.do("GET", "/api/v1/support-file", nil); strings.Contains(r.raw, "exit code") || strings.Contains(r.raw, "kernel_warnings") || !strings.Contains(r.raw, `"missing": [`) {
		t.Error(r.raw)
	}
}
