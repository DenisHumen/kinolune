// SPDX-License-Identifier: MPL-2.0

package server

import (
	"encoding/json"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/metrics"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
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
	e.srv.Updates = updproxy.New(demoUpdated(t))
	e.srv.Metrics = demoMetrics()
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

// demoUpdated is a small update agent with state for the demo: an update
// waits; check, download, install and roll back move it on.
func demoUpdated(t *testing.T) string {
	dir, err := os.MkdirTemp("", "dupd")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	sock := filepath.Join(dir, "api.sock")
	l, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	state, current, next, prev := "available", "45.20261201.1", "45.20261218.1", "45.20261120.1"
	settings := map[string]any{"channel": "stable", "auto": "download", "window": "03:00-05:00"}
	checked := time.Now().Add(-2 * time.Hour)
	dep := func(v string) map[string]any { return map[string]any{"version": v, "digest": "sha256:" + v} }
	status := func() map[string]any {
		u := map[string]any{"state": state, "current_version": current, "pending_apply": false, "last_check": checked, "operation": nil,
			"rollout": map[string]any{"allowed": true, "notes": map[string]string{
				"ru": "Быстрее сканирование медиатеки. Исправлен звук по HDMI.", "en": "Faster library scans. HDMI audio fixed.",
				"uk": "Швидше сканування медіатеки. Виправлено звук через HDMI."}, "size": 734003200}}
		if state != "up-to-date" {
			u["available"] = dep(next)
		}
		return map[string]any{"os_version": current, "booted": dep(current), "rollback": dep(prev), "rollback_queued": false,
			"update": u, "settings": settings, "tracking": "ghcr.io/denishumen/alpha-os:stable"}
	}
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		op := func(kind string) {
			w.WriteHeader(http.StatusAccepted)
			_ = json.NewEncoder(w).Encode(map[string]any{"operation": map[string]any{"kind": kind}})
		}
		switch r.Method + " " + r.URL.Path {
		case "GET /v1/status":
			_ = json.NewEncoder(w).Encode(status())
		case "GET /v1/update":
			_ = json.NewEncoder(w).Encode(status()["update"])
		case "GET /v1/settings":
			_ = json.NewEncoder(w).Encode(settings)
		case "PUT /v1/settings":
			var p map[string]any
			_ = json.NewDecoder(r.Body).Decode(&p)
			for k, v := range p {
				settings[k] = v
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"settings": settings})
		case "POST /v1/update/check":
			checked = time.Now()
			op("check")
		case "POST /v1/update/download":
			state = "downloaded"
			op("download")
		case "POST /v1/update/apply":
			current, prev, state = next, current, "up-to-date"
			op("apply")
		case "DELETE /v1/update/apply":
			_ = json.NewEncoder(w).Encode(map[string]any{"pending_apply": false})
		case "POST /v1/rollback":
			current, prev, state = prev, current, "available"
			op("rollback")
		default:
			w.WriteHeader(http.StatusNotFound)
			_, _ = w.Write([]byte(`{"error":"not_found"}`))
		}
	})}
	go func() { _ = srv.Serve(l) }()
	t.Cleanup(func() { srv.Close() })
	return sock
}

// demoMetrics is an evening hour of a home server: a film streams for a
// while, a library scan reads the disks, the CPU follows.
func demoMetrics() *metrics.Sampler {
	s := &metrics.Sampler{}
	now := time.Now()
	var pts []metrics.Point
	for i := 0; i < 360; i++ {
		x := float64(i)
		wave := 0.5 + 0.5*math.Sin(x/23)
		stream := 0.0
		if i > 120 && i < 300 {
			stream = 1
		}
		scan := 0.0
		if i > 200 && i < 240 {
			scan = 1
		}
		pts = append(pts, metrics.Point{
			T:         now.Add(time.Duration(i-360) * 10 * time.Second).UnixMilli(),
			CPU:       0.06 + 0.05*wave + 0.18*scan + 0.08*stream*math.Abs(math.Sin(x/7)),
			MemUsed:   uint64((4.1 + 0.6*scan + 0.3*wave) * 1e9),
			MemTotal:  16e9,
			NetRx:     2e4 + 1.5e5*wave,
			NetTx:     3e4 + stream*(2.4e6+6e5*math.Sin(x/5)),
			DiskRead:  stream*(2.6e6+4e5*math.Sin(x/9)) + scan*9e7,
			DiskWrite: 5e4 + scan*4e6 + 2e5*wave,
		})
	}
	s.Seed(pts)
	return s
}
