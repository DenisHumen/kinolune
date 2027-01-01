// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/ups"
)

// fakeAccounts stands in for the root helper: it checks the administrator
// password like the helper (by the accounts table) and records requests.
type fakeAccounts struct {
	mu       sync.Mutex
	reqs     []privhelper.Request
	users    []privhelper.User
	settings samba.Settings
	ssh      privhelper.SSHState
}

func (f *fakeAccounts) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reqs = append(f.reqs, req)
	adminOK := func() error {
		a, ok := accounts[req.Actor]
		if !ok || a.pass != req.ActorPassword {
			return fmt.Errorf("%w: wrong administrator password", privhelper.ErrDenied)
		}
		return nil
	}
	find := func(name string) int {
		return slices.IndexFunc(f.users, func(u privhelper.User) bool { return u.Name == name })
	}
	switch req.Op {
	case privhelper.OpUsers:
		return privhelper.Response{OK: true, Users: slices.Clone(f.users)}, nil
	case privhelper.OpUserCreate:
		if err := adminOK(); err != nil {
			return privhelper.Response{}, err
		}
		if find(req.User) >= 0 {
			return privhelper.Response{}, fmt.Errorf("%w: the name %q is taken", privhelper.ErrConflict, req.User)
		}
		if len(req.Password) < privhelper.MinPassword {
			return privhelper.Response{}, fmt.Errorf("%w: short password", privhelper.ErrBadRequest)
		}
		f.users = append(f.users, privhelper.User{Name: req.User, FullName: req.FullName, UID: 1010, Admin: *req.Admin, NAS: true, Samba: true})
	case privhelper.OpUserPassword, privhelper.OpUserAdmin, privhelper.OpUserDelete:
		if err := adminOK(); err != nil {
			return privhelper.Response{}, err
		}
		i := find(req.User)
		if i < 0 {
			return privhelper.Response{}, fmt.Errorf("%w: no such user", privhelper.ErrNotFound)
		}
		if req.Op == privhelper.OpUserDelete {
			if req.User == req.Actor {
				return privhelper.Response{}, fmt.Errorf("%w: you cannot delete yourself", privhelper.ErrConflict)
			}
			f.users = slices.Delete(f.users, i, i+1)
		}
		if req.Op == privhelper.OpUserAdmin {
			f.users[i].Admin = *req.Admin
		}
	case privhelper.OpSambaSync:
	case privhelper.OpSharingGet:
		s := f.settings
		return privhelper.Response{OK: true, Settings: &s}, nil
	case privhelper.OpSharingSet:
		folders := f.settings.Folders
		f.settings = *req.Settings
		f.settings.Folders = folders // as the helper does
		s := f.settings
		return privhelper.Response{OK: true, Settings: &s}, nil
	case privhelper.OpFolderCreate, privhelper.OpFolderSet, privhelper.OpFolderMove, privhelper.OpFolderDelete:
		if req.Erase {
			if err := adminOK(); err != nil {
				return privhelper.Response{}, err
			}
		}
		x := *req.Folder
		if req.Op == privhelper.OpFolderCreate {
			x.ID, x.Dir = "0123456789ab", x.Name
			f.settings.Folders = append(f.settings.Folders, x)
		}
		s := f.settings
		return privhelper.Response{OK: true, Settings: &s, FolderStates: map[string]privhelper.FolderState{x.ID: {Moved: 0.5}}}, nil
	case privhelper.OpUserFolders:
		f.settings.Folders = slices.Clone(f.settings.Folders)
		for i, x := range f.settings.Folders {
			if a, ok := req.Access[x.ID]; ok {
				people := maps.Clone(x.People)
				if people == nil {
					people = map[string]string{}
				}
				if delete(people, req.User); a != "" {
					people[req.User] = a
				}
				f.settings.Folders[i].People = people
			}
		}
		s := f.settings
		return privhelper.Response{OK: true, Settings: &s}, nil
	case privhelper.OpUserSMB:
		if req.User != "boris" {
			return privhelper.Response{OK: true}, nil
		}
		since := time.Now().Add(-2 * time.Hour).UTC().Truncate(time.Second)
		return privhelper.Response{OK: true, SMB: []privhelper.SMBClient{{User: "boris", Addr: "192.168.1.20", Name: "boris-pc", Since: &since, Folders: []string{"Media"}}}}, nil
	case privhelper.OpSSHGet:
		s := f.ssh
		return privhelper.Response{OK: true, SSH: &s}, nil
	case privhelper.OpSSHKeyAdd:
		f.ssh.Keys = append(slices.Clone(f.ssh.Keys), privhelper.SSHKey{ID: "SHA256:new", User: req.User, Type: "ssh-ed25519"})
		s := f.ssh
		return privhelper.Response{OK: true, SSH: &s}, nil
	case privhelper.OpSSHKeyRemove:
		f.ssh.Keys = slices.DeleteFunc(slices.Clone(f.ssh.Keys), func(k privhelper.SSHKey) bool { return k.ID == req.Key && k.User == req.User })
		s := f.ssh
		return privhelper.Response{OK: true, SSH: &s}, nil
	case privhelper.OpSSHSet:
		f.ssh.Enabled, f.ssh.Active = *req.Enabled, *req.Enabled
		s := f.ssh
		return privhelper.Response{OK: true, SSH: &s}, nil
	}
	return privhelper.Response{OK: true}, nil
}

func (f *fakeAccounts) ops() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	var out []string
	for _, r := range f.reqs {
		out = append(out, r.Op+" "+r.User)
	}
	return out
}

func (f *fakeAccounts) last() privhelper.Request {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.reqs[len(f.reqs)-1]
}

func withAccounts(e *env) *fakeAccounts {
	f := &fakeAccounts{users: []privhelper.User{
		{Name: "anna", UID: 1000, Admin: true, NAS: true, Samba: true},
		{Name: "boris", UID: 1001, NAS: true},
	}, ssh: privhelper.SSHState{AuthorizedKeys: 1, Keys: []privhelper.SSHKey{{ID: "SHA256:uNiVztksCsDhcc0u9e8BrrJXVGDLW3VJU1q9DpZ3Ubs", User: "anna", Type: "ssh-ed25519", Comment: "anna@laptop"}}}}
	e.srv.Accounts = f
	return f
}

func TestLoginSyncsSamba(t *testing.T) {
	e := newEnv(t)
	f := withAccounts(e)
	e.admin()
	// Not an administrator: no session, but the shares get the password.
	want(t, e.client().login("boris", "battery staple"), 403, "not_admin")
	want(t, e.client().login("boris", "wrong"), 401, "")
	if got := f.ops(); !slices.Equal(got, []string{"samba_sync anna", "samba_sync boris"}) {
		t.Fatal(got)
	}
	if r := f.last(); r.Password != "battery staple" {
		t.Fatalf("%+v", r)
	}
}

func TestUsersAPI(t *testing.T) {
	e := newEnv(t)
	f := withAccounts(e)
	// Every administrator-password check takes a token like a log-in; this
	// test makes more than ten in a minute.
	cfg := auth.DefaultLimiterConfig
	cfg.AttemptsPerMinute = 100
	e.srv.Limiter = auth.NewLimiter(cfg, nil)
	c := e.admin()
	r := c.do("GET", "/api/v1/users", nil)
	want(t, r, 200, "")
	if us := r.body["users"].([]any); len(us) != 2 {
		t.Fatalf("%s", r.raw)
	}
	body := map[string]any{"username": "dina", "full_name": "Dina", "password": "Dina-pass-1", "admin_password": "correct horse"}
	want(t, c.do("POST", "/api/v1/users", body, CSRFHeader, ""), 403, "csrf")
	want(t, c.do("POST", "/api/v1/users", map[string]any{"username": "dina", "password": "Dina-pass-1"}), 400, "bad_request")
	want(t, c.do("POST", "/api/v1/users", map[string]any{"username": "Dina!", "password": "x", "admin_password": "y"}), 400, "bad_request")
	r = c.do("POST", "/api/v1/users", body)
	want(t, r, 201, "")
	if r.body["name"] != "dina" || r.body["admin"] != false {
		t.Fatalf("%s", r.raw)
	}
	if q := f.last(); q.Op != privhelper.OpUsers {
		t.Fatalf("%+v", q)
	}
	if q := f.reqs[len(f.reqs)-2]; q.Actor != "anna" || q.ActorPassword != "correct horse" || q.Password != "Dina-pass-1" {
		t.Fatalf("actor not passed: %+v", q)
	}
	want(t, c.do("POST", "/api/v1/users", body), 409, "conflict")
	want(t, c.do("PUT", "/api/v1/users/dina/password", map[string]any{"password": "Dina-pass-2", "admin_password": "correct horse"}), 204, "")
	want(t, c.do("PUT", "/api/v1/users/zed/password", map[string]any{"password": "Dina-pass-2", "admin_password": "correct horse"}), 404, "not_found")
	r = c.do("PUT", "/api/v1/users/dina/admin", map[string]any{"admin": true, "admin_password": "correct horse"})
	want(t, r, 200, "")
	if r.body["admin"] != true {
		t.Fatalf("%s", r.raw)
	}
	want(t, c.do("DELETE", "/api/v1/users/anna", map[string]any{"admin_password": "correct horse"}), 409, "conflict")
	want(t, c.do("DELETE", "/api/v1/users/dina", map[string]any{"admin_password": "correct horse"}), 204, "")

	// Wrong administrator passwords count in the lockout of the session's user.
	for i := 0; i < 4; i++ {
		want(t, c.do("DELETE", "/api/v1/users/boris", map[string]any{"admin_password": "guess"}), 403, "wrong_admin_password")
	}
	r = c.do("DELETE", "/api/v1/users/boris", map[string]any{"admin_password": "guess"})
	want(t, r, 403, "wrong_admin_password")
	if r.header.Get("Retry-After") == "" {
		t.Fatalf("no lockout after 5 wrong passwords: %v", r.header)
	}
	want(t, c.do("DELETE", "/api/v1/users/boris", map[string]any{"admin_password": "correct horse"}), 429, "locked")
}

func TestSharingAPI(t *testing.T) {
	e := newEnv(t)
	f := withAccounts(e)
	c := e.admin()
	r := c.do("GET", "/api/v1/sharing", nil)
	want(t, r, 200, "")
	if r.body["media_guest_read"] != false || r.body["time_machine"] != true || len(r.body["shares"].([]any)) != 3 {
		t.Fatalf("%s", r.raw)
	}
	want(t, c.do("PUT", "/api/v1/sharing", map[string]any{"media_guest_read": "yes"}), 400, "bad_request")
	r = c.do("PUT", "/api/v1/sharing", map[string]any{"media_guest_read": true})
	want(t, r, 200, "")
	if !reflect.DeepEqual(f.settings, samba.Settings{MediaGuestRead: true}) || r.body["time_machine"] != true {
		t.Fatalf("%+v %s", f.settings, r.raw)
	}
	r = c.do("PUT", "/api/v1/sharing", map[string]any{"time_machine": false})
	want(t, r, 200, "")
	if !reflect.DeepEqual(f.settings, samba.Settings{MediaGuestRead: true, TimeMachineOff: true}) || len(r.body["shares"].([]any)) != 2 {
		t.Fatalf("%+v %s", f.settings, r.raw)
	}
}

func TestFoldersAPI(t *testing.T) {
	e := newEnv(t)
	f := withAccounts(e)
	c := e.admin()
	body := map[string]any{"name": "Docs", "pool": "tank", "everyone": "read", "people": map[string]string{"anna": "write"}, "trash": true, "versions": true}
	want(t, c.do("POST", "/api/v1/sharing/folders", body), 503, "unavailable")
	e.srv.Storage = f
	want(t, c.do("POST", "/api/v1/sharing/folders", body, CSRFHeader, ""), 403, "csrf")
	want(t, e.client().do("POST", "/api/v1/sharing/folders", body), 401, "")
	r := c.do("POST", "/api/v1/sharing/folders", body)
	want(t, r, 201, "")
	shares := r.body["shares"].([]any)
	last := shares[len(shares)-1].(map[string]any)
	if last["name"] != "Docs" || last["path"] != "/var/srv/pools/tank/shares/Docs" || last["state"].(map[string]any)["moved"] != 0.5 ||
		last["folder"].(map[string]any)["people"].(map[string]any)["anna"] != "write" {
		t.Fatalf("%s", r.raw)
	}
	at := "/api/v1/sharing/folders/0123456789ab"
	want(t, c.do("PUT", "/api/v1/sharing/folders/..%2fx", body), 404, "")
	want(t, c.do("PUT", at, body), 200, "")
	if q := f.last(); q.Op != privhelper.OpFolderSet || q.Folder.ID != "0123456789ab" || !q.Folder.Trash {
		t.Fatalf("%+v", q)
	}
	want(t, c.do("POST", at+"/move", map[string]any{"pool": "new"}), 202, "")
	if q := f.last(); q.Op != privhelper.OpFolderMove || q.Folder.Pool != "new" {
		t.Fatalf("%+v", q)
	}
	// The files go only with the password; without them none is asked for.
	want(t, c.do("DELETE", at, map[string]any{"erase_files": true}), 400, "bad_request")
	want(t, c.do("DELETE", at, map[string]any{"erase_files": true, "admin_password": "guess"}), 403, "wrong_admin_password")
	want(t, c.do("DELETE", at, map[string]any{"erase_files": true, "admin_password": "correct horse"}), 200, "")
	want(t, c.do("DELETE", at, map[string]any{}), 200, "")
	if q := f.last(); q.Erase {
		t.Fatalf("%+v", q)
	}
	// The switches never touch the folders.
	want(t, c.do("PUT", "/api/v1/sharing", map[string]any{"media_guest_read": true}), 200, "")
	if q := f.last(); q.Settings.Folders != nil || len(f.settings.Folders) != 1 {
		t.Fatalf("%+v", q)
	}
}

func TestSSHAPI(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	c := e.admin()
	r := c.do("GET", "/api/v1/ssh", nil)
	want(t, r, 200, "")
	if r.body["enabled"] != false || r.body["port_open"] != false || r.body["authorized_keys"] != float64(1) {
		t.Fatalf("%s", r.raw)
	}
	want(t, c.do("PUT", "/api/v1/ssh", map[string]any{}), 400, "bad_request")
	r = c.do("PUT", "/api/v1/ssh", map[string]any{"enabled": true})
	want(t, r, 200, "")
	if r.body["enabled"] != true || r.body["port_open"] != true {
		t.Fatalf("%s", r.raw)
	}
	if s, _, p, _ := e.bus.Zone("home"); !slices.Contains(s, "ssh") || !slices.Contains(p, "ssh") {
		t.Fatalf("ssh not opened: %v %v", s, p)
	}
	want(t, c.do("PUT", "/api/v1/ssh", map[string]any{"enabled": false}), 200, "")
	if s, _, p, _ := e.bus.Zone("home"); slices.Contains(s, "ssh") || slices.Contains(p, "ssh") {
		t.Fatalf("ssh still open: %v %v", s, p)
	}
}

func TestUPSAPI(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	d := t.TempDir()
	e.srv.UPSDir, e.srv.UPSSettings = d, filepath.Join(d, "ups.json")
	c := e.admin()
	r := c.do("GET", "/api/v1/ups", nil)
	want(t, r, 200, "")
	if r.body["ups"] != nil || r.body["settings"].(map[string]any)["shutdown_charge"] != float64(ups.DefaultCharge) {
		t.Fatalf("%s", r.raw)
	}
	if err := os.WriteFile(filepath.Join(d, "status.json"), []byte(`{"state":"battery","model":"APC","charge":64}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if r = c.do("GET", "/api/v1/ups", nil); r.body["ups"].(map[string]any)["charge"] != float64(64) {
		t.Fatalf("%s", r.raw)
	}
	for _, n := range []int{0, 9, 91} {
		want(t, c.do("PUT", "/api/v1/ups", map[string]any{"shutdown_charge": n}), 400, "bad_request")
	}
	want(t, c.do("PUT", "/api/v1/ups", map[string]any{"shutdown_charge": 50}), 200, "")
}

func TestAccountsUnavailable(t *testing.T) {
	e := newEnv(t)
	c := e.admin()
	want(t, c.do("GET", "/api/v1/users", nil), 503, "unavailable")
	e.srv.Accounts = &privhelper.Client{Socket: "/nonexistent/priv.sock"}
	want(t, c.do("GET", "/api/v1/sharing", nil), 503, "unavailable")
}

func TestPersonAPI(t *testing.T) {
	e := newEnv(t)
	f := withAccounts(e)
	f.settings.Folders = []samba.Folder{{ID: "0123456789ab", Name: "Photos", Pool: "tank", Everyone: samba.Read}}
	c := e.admin()
	r := c.do("PUT", "/api/v1/users/boris/folders", map[string]any{"folders": map[string]string{"0123456789ab": "none"}})
	want(t, r, 200, "")
	if f.settings.Folders[0].People["boris"] != samba.None || !strings.Contains(r.raw, `"boris":"none"`) {
		t.Errorf("%s", r.raw)
	}
	want(t, c.do("PUT", "/api/v1/users/boris/folders", map[string]any{}), 400, "bad_request")
	r = c.do("GET", "/api/v1/users/boris/computers", nil)
	want(t, r, 200, "")
	if l := r.body["computers"].([]any); len(l) != 1 || l[0].(map[string]any)["name"] != "boris-pc" {
		t.Errorf("%s", r.raw)
	}
	if r = c.do("GET", "/api/v1/users/anna/computers", nil); strings.TrimSpace(r.raw) != `{"computers":[]}` {
		t.Errorf("%s", r.raw)
	}
	other := e.admin()
	r = c.do("POST", "/api/v1/users/anna/sign-out", nil)
	want(t, r, 200, "")
	if r.body["ended"] != float64(1) || r.body["media"] != true || !slices.Contains(f.ops(), privhelper.OpUserSMBEnd+" anna") {
		t.Errorf("%s %v", r.raw, f.ops())
	}
	want(t, other.do("GET", "/api/v1/session", nil), 401, "unauthorized")
	want(t, c.do("GET", "/api/v1/session", nil), 200, "")
}
