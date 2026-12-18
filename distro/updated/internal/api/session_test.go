// SPDX-License-Identifier: MPL-2.0

package api

import (
	"context"
	"log/slog"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/updated/internal/agent"
	"github.com/DenisHumen/kinolune/distro/updated/internal/bootc"
	"github.com/DenisHumen/kinolune/distro/updated/internal/fakebootc"
)

// fakeAuth answers allow and remembers whom it was asked about.
type fakeAuth struct {
	mu    sync.Mutex
	allow bool
	asked []Cred
}

func (f *fakeAuth) Allowed(_ context.Context, c Cred) (bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.asked = append(f.asked, c)
	return f.allow, nil
}

// startSession serves the session API of a real agent on a fake bootc.
func startSession(t *testing.T, auth Authorizer) *fixture {
	t.Helper()
	dir, err := os.MkdirTemp("", "aus")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	f := &fixture{fb: fakebootc.New(ref, fakebootc.Image{Digest: "sha256:v1", Version: "45.1"}), logs: &syncBuf{}}
	log := slog.New(slog.NewJSONHandler(f.logs, nil))
	f.a = agent.New(agent.Config{StateDir: filepath.Join(dir, "state"), Logger: log}, bootc.Client{R: f.fb}, agent.NoVeto{},
		agent.RebootFunc(func(context.Context) error { f.reboots++; f.fb.Boot(); return nil }))
	f.a.Start(context.Background())
	f.sock = filepath.Join(dir, "session.sock")
	ln, err := net.Listen("unix", f.sock)
	if err != nil {
		t.Fatal(err)
	}
	srv := (&Server{A: f.a, Log: log}).NewSessionHTTPServer(auth)
	go srv.Serve(ln)
	t.Cleanup(func() { srv.Close(); f.a.Wait() })
	f.c = &http.Client{
		Timeout: 5 * time.Second,
		Transport: &http.Transport{DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", f.sock)
		}},
	}
	return f
}

func TestSessionReadsWithoutAsking(t *testing.T) {
	auth := &fakeAuth{}
	f := startSession(t, auth)
	if code, m := f.do(t, "GET", "/v1/status", ""); code != 200 || m["update"] == nil {
		t.Fatalf("status %d %v", code, m)
	}
	if len(auth.asked) != 0 {
		t.Fatalf("reading asked polkit: %v", auth.asked)
	}
}

func TestSessionUpdatesWhenAllowed(t *testing.T) {
	if !isLinux() {
		t.Skip("peer credentials are Linux-only")
	}
	auth := &fakeAuth{allow: true}
	f := startSession(t, auth)
	f.fb.Publish(ref, fakebootc.Image{Digest: "sha256:v2", Version: "45.2"})
	if code, _ := f.do(t, "POST", "/v1/update/check", ""); code != 202 {
		t.Fatalf("check %d", code)
	}
	f.a.Wait()
	if code, _ := f.do(t, "POST", "/v1/update/download", ""); code != 202 {
		t.Fatalf("download %d", code)
	}
	f.a.Wait()
	if code, _ := f.do(t, "POST", "/v1/update/apply", `{"when":"now"}`); code != 202 {
		t.Fatalf("apply %d", code)
	}
	f.a.Wait()
	if f.reboots != 1 {
		t.Fatalf("reboots = %d", f.reboots)
	}
	if _, m := f.do(t, "GET", "/v1/status", ""); m["booted"].(map[string]any)["version"] != "45.2" {
		t.Fatalf("after the update: %v", m["booted"])
	}
	// The peer polkit was asked about is this very process.
	if len(auth.asked) != 3 || auth.asked[0].PID != int32(os.Getpid()) || auth.asked[0].UID != uint32(os.Getuid()) {
		t.Fatalf("asked about %v", auth.asked)
	}
}

func TestSessionRefusedWithoutPolkit(t *testing.T) {
	auth := &fakeAuth{allow: false}
	f := startSession(t, auth)
	f.fb.Publish(ref, fakebootc.Image{Digest: "sha256:v2", Version: "45.2"})
	for _, c := range []struct{ method, path, body string }{
		{"POST", "/v1/update/check", ""},
		{"POST", "/v1/update/download", ""},
		{"POST", "/v1/update/apply", `{"when":"now"}`},
		{"DELETE", "/v1/update/apply", ""},
		{"POST", "/v1/rollback", `{"reboot":true}`},
	} {
		if code, m := f.do(t, c.method, c.path, c.body); code != 403 || m["code"] != "forbidden" {
			t.Errorf("%s %s: %d %v", c.method, c.path, code, m)
		}
	}
	f.a.Wait()
	if f.reboots != 0 {
		t.Fatalf("rebooted %d times", f.reboots)
	}
	if _, m := f.do(t, "GET", "/v1/update", ""); m["state"] != agent.PhaseUpToDate {
		t.Fatalf("something ran: %v", m)
	}
}

// Channel, automatic mode and window are the admin's, not the session's.
func TestSessionHasNoSettings(t *testing.T) {
	f := startSession(t, &fakeAuth{allow: true})
	for _, method := range []string{"GET", "PUT"} {
		if code, _ := f.do(t, method, "/v1/settings", `{"channel":"beta"}`); code != 404 && code != 405 {
			t.Errorf("%s /v1/settings: %d", method, code)
		}
	}
	if f.a.Settings().Channel != "stable" {
		t.Fatal("channel changed")
	}
}
