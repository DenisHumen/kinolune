// SPDX-License-Identifier: MPL-2.0

package client_test

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
)

// absent are the fields the recorded server does not send in this state; each
// was checked against the Go types of distro/admin and distro/updated.
var absent = map[string]string{
	"storage: pools.title":                   "sent only for a pool that a person has named (DIST-046)",
	"storage: pools.system":                  "sent only for the pool on the system disk (DIST-077)",
	"storage: pools.health.change.phase":     "sent only while a pool is changed (DIST-046)",
	"storage: pools.health.change.back":      "sent only while a pool is changed (DIST-046)",
	"storage: pools.health.change.progress":  "sent only while a pool is changed (DIST-046)",
	"storage: pools.health.change.error":     "sent only while a pool is changed (DIST-046)",
	"storage: pools.health.members.errors":   "sent only when there are some",
	"storage: pools.health.interrupted":      "sent only after a replacement that was cut off (BUG-396)",
	"storage: pools.health.folder_away":      "sent only while the media folder is not mounted (BUG-396)",
	"storage: pools.health.read_only":        "sent only for a pool that started without a disk (BUG-421)",
	"storage: pools.health.problem":          "sent only when something is wrong (BUG-396)",
	"storage: pools.health.old_disks":        "sent only while a replaced disk is in the machine (BUG-396)",
	"storage: pools.health.old_disks.device": "sent only while a replaced disk is in the machine (BUG-396)",
	"storage: pools.health.old_disks.model":  "sent only while a replaced disk is in the machine (BUG-396)",
	"storage: pools.health.old_disks.serial": "sent only while a replaced disk is in the machine (BUG-396)",
	"storage: pools.health.old_disks.size":   "sent only while a replaced disk is in the machine (BUG-396)",
	"storage: pools.health.one_copy":         "sent only while a second copy is missing (BUG-396)",
	"storage-archives: archives.last.errors": "sent only when a check has found some (DIST-023)",
	"storage-archives: archives.last.broken": "sent only when a check has found some (DIST-023)",
	"storage-archives: archives.last.error":  "sent only after a job that failed (DIST-023)",
	"storage-archives: archives.last.lost":   "sent only after a replacement that lost files (DIST-023)",
	"update: staged":                         "",
	"update: last_apply":                     "",
	"update: next_window":                    "",
	"update: update.operation.kind":          "no operation runs",
	"update: update.operation.started_at":    "no operation runs",
	"update: update.last_error":              "",
	"update: update.failed":                  "sent only when the version came back (BUG-392)",
	"update: update.older.version":           "sent only when the channel is behind (BUG-387)",
	"update: update.older.digest":            "sent only when the channel is behind (BUG-387)",
}

// The answers of the real server (written by TestConsoleFixtures of
// distro/admin) have every field this client reads.
func TestContract(t *testing.T) {
	for name, v := range map[string]any{
		"session": client.Session{}, "info": client.Info{}, "system": client.System{}, "history": client.History{},
		"notices": client.Notices{}, "storage": client.Storage{}, "plan": client.PlanAnswer{}, "disks": client.Disks{},
		"sharing": client.Sharing{}, "services": client.Services{}, "journal": client.Journal{}, "network-trial": client.Network{},
		"connections-fixed": client.Connections{}, "firewall": client.Firewall{}, "ssh": client.SSH{}, "users": client.Users{}, "update": client.Update{},
		"storage-archives": struct {
			Archives []client.Archive `json:"archives"`
		}{},
	} {
		b, err := os.ReadFile(filepath.Join(fake.Dir(), name+".json"))
		if err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(b, reflect.New(reflect.TypeOf(v)).Interface()); err != nil {
			t.Errorf("%s: %v", name, err)
		}
		var got any
		_ = json.Unmarshal(b, &got)
		for _, f := range fields(reflect.TypeOf(v), "") {
			if name == "storage" && strings.HasPrefix(f, "archives.") {
				continue // storage-archives has them
			}
			_, known := absent[name+": "+f]
			if found := has(got, strings.Split(f, ".")); !found && !known {
				t.Errorf("%s has no %s", name, f)
			} else if found && known {
				t.Errorf("%s has %s: take it off the list", name, f)
			}
		}
	}
}

func fields(t reflect.Type, at string) []string {
	switch {
	case t == reflect.TypeOf(time.Time{}):
		return nil
	case t.Kind() == reflect.Pointer, t.Kind() == reflect.Slice:
		return fields(t.Elem(), at)
	case t.Kind() != reflect.Struct:
		return nil
	}
	var out []string
	for i := range t.NumField() {
		f := t.Field(i)
		name := at + f.Tag.Get("json")
		deeper := fields(f.Type, name+".")
		if len(deeper) == 0 {
			out = append(out, name)
		} else if _, skip := absent["update: "+name]; skip {
			out = append(out, name)
		} else {
			out = append(out, deeper...)
		}
	}
	return out
}

// has finds a field in an answer; in a list one element with it is enough.
func has(v any, path []string) bool {
	switch v := v.(type) {
	case []any:
		for _, x := range v {
			if has(x, path) {
				return true
			}
		}
		return false
	case map[string]any:
		x, ok := v[path[0]]
		if !ok || len(path) == 1 {
			return ok
		}
		return has(x, path[1:])
	}
	return false
}

func TestSession(t *testing.T) {
	api := fake.New(t)
	c, ctx := api.Client(), context.Background()
	var s client.System
	if err := c.Get(ctx, "/system", &s); client.Code(err) != "unauthorized" {
		t.Error("before the log-in:", err)
	}
	if err := c.Login(ctx, fake.User, "wrong"); client.Code(err) != "invalid_credentials" || c.User() != "" {
		t.Error(err, c.User())
	}
	if err := c.Login(ctx, fake.User, fake.Password); err != nil || c.User() != fake.User {
		t.Fatal(err, c.User())
	}
	if err := c.Get(ctx, "/system", &s); err != nil || s.CPUs == 0 {
		t.Error(err, s)
	}
	// The CSRF token goes with a change: the fake refuses one without it.
	if err := c.Change(ctx, "PUT", "/sharing", map[string]bool{"time_machine": true}, nil); err != nil {
		t.Error(err)
	}
	// A new log-in ends the session before it.
	if err := c.Login(ctx, fake.User, fake.Password); err != nil || api.Sessions() != 1 {
		t.Error(err, api.Sessions())
	}
	c.Logout(ctx)
	if c.User() != "" || api.Sessions() != 0 {
		t.Error("still logged in")
	}
}

func server(t *testing.T, h http.HandlerFunc) *client.Client {
	s := httptest.NewServer(h)
	t.Cleanup(s.Close)
	return client.NewDial(func(ctx context.Context) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "tcp", s.Listener.Addr().String())
	})
}

func TestErrors(t *testing.T) {
	body, status, retry := "", 500, ""
	c := server(t, func(w http.ResponseWriter, _ *http.Request) {
		if retry != "" {
			w.Header().Set("Retry-After", retry)
		}
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	})
	get := func() *client.Error {
		t.Helper()
		var e *client.Error
		if err := c.Get(context.Background(), "/x", nil); !errors.As(err, &e) {
			t.Fatal(err)
		}
		return e
	}
	body, status, retry = `{"error":"locked","message":"later"}`, 429, "12"
	if e := get(); e.Code != "locked" || e.Retry != 12*time.Second {
		t.Error(e)
	}
	// alpha-updated: the text in error, the code in code.
	body, status, retry = `{"error":"no \u001b[31msuch window","code":"bad_request"}`, 400, ""
	if e := get(); e.Code != "bad_request" || e.Message != "no such window" {
		t.Errorf("%q", e.Message)
	}
	body = `<html>`
	if e := get(); e.Code != "http_400" {
		t.Error(e)
	}
	body, status = `{"hostname":`, 200
	var v client.Info
	if err := c.Get(context.Background(), "/x", &v); client.Code(err) != "system" {
		t.Error(err)
	}
}

// Names of disks and networks and lines of logs come from outside: none may
// drive the terminal.
func TestClean(t *testing.T) {
	c := server(t, func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"notices":[{"id":"a","params":{"x":"\u001b]0;title\u0007ok\u009b2J"}}]}`))
	})
	var v client.Notices
	if err := c.Get(context.Background(), "/notices", &v); err != nil {
		t.Fatal(err)
	}
	if s := v.Notices[0].Params["x"]; strings.ContainsAny(s, "\x1b\x07\u009b") || !strings.Contains(s, "ok") {
		t.Errorf("%q", s)
	}
}

func TestDownAndUnsure(t *testing.T) {
	c := client.New(filepath.Join(t.TempDir(), "none.sock"))
	if err := c.Get(context.Background(), "/info", nil); !errors.Is(err, client.ErrDown) {
		t.Error(err)
	}
	if err := c.Change(context.Background(), "POST", "/x", nil, nil); !errors.Is(err, client.ErrDown) {
		t.Error("nothing was sent:", err)
	}
	var n atomic.Int32
	c = server(t, func(w http.ResponseWriter, _ *http.Request) {
		n.Add(1)
		conn, _, _ := w.(http.Hijacker).Hijack()
		_ = conn.Close()
	})
	// The connection broke after the request: it may have been done, so it is
	// neither «down» nor sent again.
	if err := c.Change(context.Background(), "POST", "/x", map[string]int{}, nil); !errors.Is(err, client.ErrTimeout) || n.Load() != 1 {
		t.Error(err, n.Load())
	}
}

// The session ends on the server also when the program has been told to stop,
// and a second Logout does not return while the first is on its way: the
// program would end before the request.
func TestLogoutAtTheEnd(t *testing.T) {
	api := fake.New(t)
	c := api.Client()
	ctx, stop := context.WithCancel(context.Background())
	if err := c.Login(ctx, fake.User, fake.Password); err != nil {
		t.Fatal(err)
	}
	stop()
	c.Logout(ctx)
	if n := api.Sessions(); n != 0 {
		t.Error("sessions left", n)
	}

	began, ended := make(chan struct{}), atomic.Bool{}
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodDelete {
			close(began)
			time.Sleep(100 * time.Millisecond)
			ended.Store(true)
			return
		}
		http.SetCookie(w, &http.Cookie{Name: "__Host-alpha_admin", Value: "s1", Path: "/", Secure: true})
		_, _ = w.Write([]byte(`{"user":"anna","csrf_token":"c1"}`))
	}))
	defer slow.Close()
	c = client.NewDial(func(ctx context.Context) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "tcp", slow.Listener.Addr().String())
	})
	if err := c.Login(context.Background(), fake.User, fake.Password); err != nil {
		t.Fatal(err)
	}
	go c.Logout(context.Background())
	<-began
	c.Logout(context.Background())
	if !ended.Load() {
		t.Error("the second Logout did not wait for the first")
	}
}

// BUG-428: the version for people, the build only as a detail.
func TestVersionForPeople(t *testing.T) {
	for v, want := range map[string][2]string{
		"0.1.0-alpha.1+45.20261230.1700": {"0.1.0-alpha.1", "0.1.0-alpha.1 (45.20261230.1700)"},
		"45.20261225.1644":               {"45.20261225.1644", "45.20261225.1644"},
		"":                               {"", ""},
	} {
		if got := [2]string{client.Release(v), client.ShowVersion(v)}; got != want {
			t.Errorf("%q: %q, want %q", v, got, want)
		}
	}
}
