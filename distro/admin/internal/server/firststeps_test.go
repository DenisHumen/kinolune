// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

func TestFirstSteps(t *testing.T) {
	e := newEnv(t)
	f := withAccounts(e)
	e.srv.FirstSteps = filepath.Join(t.TempDir(), "first-steps.json")
	var pools []storage.Pool
	e.srv.pools = func() []storage.Pool { return pools }
	c := e.admin()
	states := func(r resp) string {
		t.Helper()
		want(t, r, 200, "")
		var out []string
		for _, x := range r.body["steps"].([]any) {
			out = append(out, x.(map[string]any)["state"].(string))
		}
		return strings.Join(out, " ") + " > " + r.body["next"].(string)
	}
	get := func() string { t.Helper(); return states(c.do("GET", "/api/v1/first-steps", nil)) }
	if got := get(); got != "todo unknown none unknown > storage" {
		t.Errorf("a fresh system without its media server: %s", got)
	}

	// The media server: a library without files, a phone that was sent away.
	var libraries, devices, users atomic.Value
	users.Store(`{"users":[{"name":"anna","sessions":0},{"name":"old"}]}`)
	libraries.Store(`{"libraries":[{"files":0}]}`)
	devices.Store(`{"devices":[{"kind":"server"},{"kind":"phone","revoked_ms":5}]}`)
	dir, err := os.MkdirTemp("", "door")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	ln, err := net.Listen("unix", dir+"/s")
	if err != nil {
		t.Fatal(err)
	}
	m := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Header.Get(mediaproxy.UserHeader) != "anna":
			w.WriteHeader(http.StatusUnauthorized)
		case r.URL.Path == "/api/v1/libraries/status":
			_, _ = w.Write([]byte(libraries.Load().(string)))
		case r.URL.Path == "/api/v1/devices":
			_, _ = w.Write([]byte(devices.Load().(string)))
		case r.URL.Path == "/api/v1/users":
			_, _ = w.Write([]byte(users.Load().(string)))
		}
	})}
	go func() { _ = m.Serve(ln) }()
	t.Cleanup(func() { m.Close() })
	e.srv.Media = mediaproxy.New(dir + "/s")
	if got := get(); got != "todo todo none todo > storage" {
		t.Errorf("nothing done: %s", got)
	}
	want(t, c.do("PUT", "/api/v1/first-steps", map[string]any{"skipped": []string{"disks"}}), 400, "bad_request")
	if got := states(c.do("PUT", "/api/v1/first-steps", map[string]any{"skipped": []string{"storage"}})); got != "skipped todo none todo > films" {
		t.Errorf("without a pool: %s", got)
	}
	// A media archive is a storage too.
	e.srv.archives = func() []archive.Archive { return []archive.Archive{{Name: "cinema"}} }
	if x := e.srv.lookAtStep(httptest.NewRequest("GET", "/", nil), nil, StepStorage); x.State != StepDone {
		t.Errorf("an archive: %+v", x)
	}
	e.srv.archives = nil
	// An app with a name and a password is no paired device, but is in.
	users.Store(`{"users":[{"name":"anna","sessions":0},{"name":"boris","sessions":1}]}`)
	if x := e.srv.lookAtStep(httptest.NewRequest("GET", "/", nil), &auth.Session{User: "anna"}, StepPhone); x.State != StepDone {
		t.Errorf("signed in with a password: %+v", x)
	}
	users.Store(`{"users":[]}`)
	// Done on other pages: it counts, a skipped step too.
	pools = []storage.Pool{{Name: "tank"}}
	libraries.Store(`{"libraries":[{"files":0},{"files":12}]}`)
	if got := get(); got != "done done todo todo > folder" {
		t.Errorf("a pool and films: %s", got)
	}
	f.settings.Folders = []samba.Folder{{ID: "0123456789ab", Name: "Photos", Pool: "tank"}}
	devices.Store(`{"devices":[{"kind":"phone"}]}`)
	r := c.do("GET", "/api/v1/first-steps", nil)
	if got := states(r); got != "done done done done > " || r.body["finished"] != true {
		t.Errorf("all done: %s", r.raw)
	}
	// What was done stays done, also without the pool and the media server.
	pools, f.settings.Folders = nil, nil
	m.Close()
	r = c.do("PUT", "/api/v1/first-steps", map[string]any{"hidden": true})
	if got := states(r); got != "done done done done > " || r.body["hidden"] != true {
		t.Errorf("a year later: %s", r.raw)
	}
	want(t, e.client().do("GET", "/api/v1/first-steps", nil), 401, "unauthorized")
}
