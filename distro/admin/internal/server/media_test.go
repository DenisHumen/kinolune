// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
)

// fakeMedia is the door of a media server that remembers what came in.
type fakeMedia struct {
	mu   sync.Mutex
	seen []string
}

func (f *fakeMedia) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	f.mu.Lock()
	f.seen = append(f.seen, fmt.Sprintf("%s %s as %s %s", r.Method, r.URL.RequestURI(), r.Header.Get(mediaproxy.UserHeader), body))
	f.mu.Unlock()
	for _, h := range []string{"Cookie", "Authorization", CSRFHeader} {
		if r.Header.Get(h) != "" {
			http.Error(w, h+" got through", http.StatusTeapot)
			return
		}
	}
	w.Header().Set("Content-Security-Policy", "default-src 'none'")
	w.Header().Set("Set-Cookie", "theirs=1")
	switch {
	case strings.Contains(r.URL.Path, "/images/"):
		w.Header().Set("Content-Type", "image/webp")
		w.Header().Set("Cache-Control", "private, max-age=86400")
		_, _ = w.Write([]byte("poster"))
	case r.URL.Path == "/api/v1/users":
		w.WriteHeader(http.StatusUnauthorized)
	case strings.HasPrefix(r.URL.Path, "/system/"):
		w.WriteHeader(http.StatusNoContent)
	default:
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"libraries":[]}`))
	}
}

func (f *fakeMedia) requests() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.seen...)
}

func (f *fakeMedia) wait(t *testing.T, want string) {
	t.Helper()
	for range 200 {
		for _, s := range f.requests() {
			if s == want {
				return
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("no %q in %q", want, f.requests())
}

func withMedia(t *testing.T, e *env) (*fakeMedia, func()) {
	t.Helper()
	// Short: a unix socket path has little room.
	dir, err := os.MkdirTemp("", "door")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	sock := filepath.Join(dir, "door.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	f := &fakeMedia{}
	srv := &http.Server{Handler: f}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { srv.Close() })
	e.srv.Media = mediaproxy.New(sock)
	return f, func() { srv.Close() }
}

func TestMediaUnderOneSignIn(t *testing.T) {
	e := newEnv(t)
	f, stop := withMedia(t, e)
	want(t, e.client().do("GET", "/api/v1/media/libraries", nil), 401, "unauthorized")
	if got := f.requests(); len(got) != 0 {
		t.Fatalf("asked for nobody: %q", got)
	}
	c := e.admin()
	r := c.do("GET", "/api/v1/media/libraries?x=1%262", nil)
	want(t, r, 200, "")
	if r.raw != `{"libraries":[]}` {
		t.Fatal(r.raw)
	}
	want(t, c.do("POST", "/api/v1/media/libraries", map[string]any{"name": "Films"}, CSRFHeader, ""), 403, "csrf")
	want(t, c.do("POST", "/api/v1/media/libraries", map[string]any{"name": "Films"}), 200, "")
	got := f.requests()
	if len(got) != 2 || got[0] != "GET /api/v1/libraries?x=1%262 as anna " || got[1] != `POST /api/v1/libraries as anna {"name":"Films"}` {
		t.Fatalf("%q", got)
	}
	// Its "sign in" must not look like the end of the session here.
	want(t, c.do("GET", "/api/v1/media/users", nil), 502, "media_failed")
	stop()
	want(t, c.do("GET", "/api/v1/media/libraries", nil), 503, "media_unavailable")
	e.srv.Media = nil
	want(t, c.do("GET", "/api/v1/media/libraries", nil), 503, "media_unavailable")
}

func TestMediaPosters(t *testing.T) {
	e := newEnv(t)
	withMedia(t, e)
	c := e.admin()
	resp, err := c.hc.Get(e.ts.URL + "/api/v1/media/items/a%2Fb/images/poster")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	h := resp.Header
	if resp.StatusCode != 200 || h.Get("Content-Type") != "image/webp" || len(h.Values("Cache-Control")) != 1 || h.Get("Cache-Control") != "private, max-age=86400" {
		t.Fatalf("%d %v", resp.StatusCode, h)
	}
	if v := h.Values("Content-Security-Policy"); len(v) != 1 || !strings.Contains(v[0], "'self'") || h.Get("Set-Cookie") != "" {
		t.Fatalf("%v", h)
	}
}

func TestMediaTable(t *testing.T) {
	for _, tc := range []struct {
		method, path string
		ok, known    bool
	}{
		{"GET", "libraries", true, true},
		{"DELETE", "libraries", false, true},
		{"PATCH", "libraries/7", true, true},
		// A word of its own, not a library called "scan".
		{"POST", "libraries/scan", true, true},
		{"DELETE", "libraries/scan", false, true},
		{"GET", "review/poster", true, true},
		{"PUT", "review/poster", false, true},
		{"GET", "auth/me", false, false},
		{"POST", "auth/login", false, false},
		{"GET", "family/key", false, false},
		{"GET", "sync", false, false},
		{"GET", "stream/x/y", false, false},
		{"GET", "items/..", false, false},
		{"GET", "items/%2e%2E/images/poster", false, false},
		{"GET", "items//images/poster", false, false},
		{"GET", "", false, false},
	} {
		if ok, known := mediaproxy.Find(tc.method, tc.path); ok != tc.ok || known != tc.known {
			t.Errorf("%s %s: %v %v", tc.method, tc.path, ok, known)
		}
	}
	e := newEnv(t)
	withMedia(t, e)
	c := e.admin()
	want(t, c.do("GET", "/api/v1/media/auth/me", nil), 404, "not_found")
	want(t, c.do("DELETE", "/api/v1/media/libraries", nil), 405, "method_not_allowed")
}

func TestMediaHearsAboutPeople(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	f, _ := withMedia(t, e)
	c := e.admin()
	want(t, c.do("PUT", "/api/v1/users/boris/password", map[string]any{"password": "Boris-pass-2", "admin_password": "correct horse"}), 204, "")
	f.wait(t, "POST /system/users/boris/password-changed as  ")
	f.wait(t, `PUT /system/users as  {"users":[{"name":"anna","admin":true},{"name":"boris","admin":false}]}`)
	want(t, c.do("DELETE", "/api/v1/users/boris", map[string]any{"admin_password": "correct horse"}), 204, "")
	f.wait(t, `PUT /system/users as  {"users":[{"name":"anna","admin":true}]}`)
}

// DIST-073: the app at home asks the media server for the notices.
func TestNoticesReachTheMediaServer(t *testing.T) {
	e := newEnv(t)
	f, _ := withMedia(t, e)
	e.srv.Notices = &notify.Store{Dir: t.TempDir()}
	if _, _, err := e.srv.Notices.Add(notify.Notice{Key: "k", Code: notify.CodeRAIDDegraded, Level: notify.Critical, Params: map[string]string{"pool": "media"}}); err != nil {
		t.Fatal(err)
	}
	ctx, stop := context.WithCancel(t.Context())
	done := make(chan struct{})
	go func() { e.srv.KeepNotices(ctx); close(done) }()
	for range 200 {
		if len(f.requests()) > 0 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	stop()
	<-done
	got := strings.Join(f.requests(), "\n")
	for _, part := range []string{"PUT /system/notices as  ", `"level":"critical"`, `"at_ms":`, `"uk":{"title":`} {
		if !strings.Contains(got, part) {
			t.Errorf("no %q in %s", part, got)
		}
	}
}
