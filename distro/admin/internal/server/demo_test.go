// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net"
	"net/http"
	"os"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
)

// TestDemoServer is not a test: with ALPHA_ADMIN_DEMO=<addr> it serves the
// web interface on a fake system (fake D-Bus, update agent, root helper)
// until it is stopped, for design work on the admin (DIST-040). Sign in as
// anna / "correct horse". Plain HTTP: open it as http://localhost:<port>
// (an SSH tunnel), where browsers keep Secure cookies.
//
//	ALPHA_ADMIN_DEMO=127.0.0.1:8790 go test ./internal/server -run TestDemoServer -timeout 0
func TestDemoServer(t *testing.T) {
	addr := os.Getenv("ALPHA_ADMIN_DEMO")
	if addr == "" {
		t.Skip("ALPHA_ADMIN_DEMO is not set")
	}
	e := newEnv(t)
	withAccounts(e)
	store := &notify.Store{Dir: t.TempDir()}
	_, _, _ = store.Add(notify.Notice{Key: "smart:sdb", Code: notify.CodeSMART, Level: notify.Warning,
		Params: map[string]string{"disk": "sdb", "message": "Reallocated sectors: 24 (was 0)"}})
	_, _, _ = store.Add(notify.Notice{Key: "space:media", Code: notify.CodeSpaceLow, Level: notify.Warning,
		Params: map[string]string{"path": "/srv/media", "percent": "87", "free": "512 GB"}})
	e.srv.Notices = store
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("demo admin on http://%s", ln.Addr())
	// The server only trusts https origins; the demo is plain HTTP behind a
	// tunnel, so it drops them (the CSRF token is still checked).
	t.Fatal(http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.Header.Del("Origin")
		r.Header.Del("Referer")
		e.srv.ServeHTTP(w, r)
	})))
}
