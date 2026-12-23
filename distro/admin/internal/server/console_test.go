// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
)

// consoleEnv serves the environment on a unix socket like alpha-admin does
// (DIST-039). label replaces the peer's uid when it is not nil.
func consoleEnv(t *testing.T, label *atomic.Value) (*env, func() *client) {
	t.Helper()
	if runtime.GOOS != "linux" {
		t.Skip("SO_PEERCRED is Linux only")
	}
	e := newEnv(t)
	withAccounts(e)
	dir, err := os.MkdirTemp("", "cons")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	sock := filepath.Join(dir, "console.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	hs := &http.Server{Handler: e.srv, ConnContext: func(ctx context.Context, c net.Conn) context.Context {
		if label != nil {
			return context.WithValue(ctx, peerKey{}, label.Load())
		}
		return ConsoleConn(ctx, c)
	}}
	go func() { _ = hs.Serve(ln) }()
	t.Cleanup(func() { hs.Close() })
	return e, func() *client {
		c := e.client()
		// Every request gets its own connection; the address stays https, so
		// the jar keeps the Secure cookie, the socket speaks plain HTTP.
		c.hc.Transport = &http.Transport{DisableKeepAlives: true, DialTLSContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", sock)
		}}
		return c
	}
}

// routesOf lists the routes of server.go, so that a new one is covered by
// the socket checks without a word here.
func routesOf(t *testing.T) (out [][2]string) {
	t.Helper()
	src, err := os.ReadFile("server.go")
	if err != nil {
		t.Fatal(err)
	}
	fill := strings.NewReplacer("{unit}", "smb.service", "{uuid}", "00000000-0000-0000-0000-000000000000", "{name}", "media",
		"{device}", "sda1", "{id}", "x", "{action}", "reboot")
	for _, m := range regexp.MustCompile(`HandleFunc\("([A-Z]+) (/api/v1/[^"]+)", s\.admin\(`).FindAllStringSubmatch(string(src), -1) {
		out = append(out, [2]string{m[1], fill.Replace(m[2])})
	}
	for _, r := range updproxy.Routes {
		out = append(out, [2]string{r.Method, updatePrefix + r.Path})
	}
	if len(out) < 40 {
		t.Fatalf("only %d routes found", len(out))
	}
	return out
}

func TestConsoleSocketNeedsLogin(t *testing.T) {
	e, dial := consoleEnv(t, nil)
	c := dial()
	for _, r := range routesOf(t) {
		if got := c.do(r[0], r[1], nil); got.code != 401 || got.body["error"] != "unauthorized" {
			t.Errorf("%s %s without a log-in: %d %s", r[0], r[1], got.code, got.raw)
		}
	}
	want(t, c.do("GET", "/api/v1/info", nil), 200, "")
	want(t, c.do("GET", "/api/v1/openapi.yaml", nil), 200, "")
	if got := append(e.bus.Calls(), e.updated.requests()...); len(got) != 0 {
		t.Fatalf("reached the system: %q", got)
	}
}

func TestConsoleSocketNeedsCSRF(t *testing.T) {
	e, dial := consoleEnv(t, nil)
	c := dial()
	want(t, c.login("anna", "correct horse"), 200, "")
	want(t, c.do("GET", "/api/v1/services", nil), 200, "")
	for _, r := range routesOf(t) {
		if r[0] == "GET" {
			continue
		}
		if got := c.do(r[0], r[1], nil, CSRFHeader, ""); got.code != 403 || got.body["error"] != "csrf" {
			t.Errorf("%s %s without a CSRF token: %d %s", r[0], r[1], got.code, got.raw)
		}
	}
	if got := e.bus.Calls(); len(got) != 0 {
		t.Fatalf("reached D-Bus: %q", got)
	}
}

// The uid is a name for the log, never a right: uid 0 logs in like anyone.
func TestConsoleSocketUIDIsNoRight(t *testing.T) {
	var label atomic.Value
	label.Store("local:uid=0")
	_, dial := consoleEnv(t, &label)
	c := dial()
	want(t, c.do("GET", "/api/v1/services", nil), 401, "unauthorized")
	want(t, c.login("root", ""), 401, "invalid_credentials")
	want(t, c.login("boris", "battery staple"), 403, "not_admin")
	want(t, c.do("GET", "/api/v1/services", nil), 401, "unauthorized")
}

func TestConsoleSocketLimiterPerUID(t *testing.T) {
	var label atomic.Value
	label.Store("local:uid=1000")
	_, dial := consoleEnv(t, &label)
	for range 5 {
		want(t, dial().login("anna", "guess"), 401, "invalid_credentials")
	}
	want(t, dial().login("anna", "correct horse"), 429, "locked")
	// A header does not make a new client.
	r := dial().do("POST", "/api/v1/session", map[string]string{"username": "anna", "password": "correct horse"},
		"X-Forwarded-For", "10.0.0.9", "X-Real-IP", "10.0.0.9")
	want(t, r, 429, "locked")
	label.Store("local:uid=1001")
	want(t, dial().login("anna", "correct horse"), 200, "")
}

// Over TCP the label never applies; on the socket it is the real uid.
func TestPeerLabel(t *testing.T) {
	r := httptest.NewRequest("GET", "/", nil)
	r.RemoteAddr = "192.168.1.31:5000"
	r.Header.Set("X-Forwarded-For", "local:uid=0")
	if got := peerIP(r); got != "192.168.1.31" {
		t.Errorf("%q", got)
	}
	e, dial := consoleEnv(t, nil)
	c := dial()
	want(t, c.login("anna", "correct horse"), 200, "")
	u := mustURL(e.ts.URL)
	sess, ok := e.srv.Sessions.Get(c.hc.Jar.Cookies(u)[0].Value)
	if !ok || sess.Role != auth.RoleAdmin || sess.Addr != "local:uid="+strconv.Itoa(os.Getuid()) {
		t.Fatalf("%+v", sess)
	}
}
