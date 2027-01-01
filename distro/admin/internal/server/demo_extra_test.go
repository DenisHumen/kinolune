// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/webui"
)

// What only the demo of the web interface has: more disks, an encrypted pool,
// files, a media server, and pages read from disk. The tests and the fixtures
// of the console are made without it.

// demoDrives adds to the three drives of the fake bus: two of an encrypted
// pool, a free one, and one that dropped out of use.
type demoDrives struct{ Disks }

func (d demoDrives) List(ctx context.Context) (system.DiskReport, error) {
	rep, err := d.Disks.List(ctx)
	temp, hours := 34.0, uint64(9100)
	ok := system.Health{Status: "ok", SmartSupported: true, SmartEnabled: true, TemperatureC: &temp, PowerOnHours: &hours}
	add := func(dev, model, serial string, size uint64, blocks ...system.Block) {
		whole := system.Block{Device: "/dev/" + dev, Size: size}
		rep.Drives = append(rep.Drives, system.Drive{ID: strings.ReplaceAll(model, " ", "-") + "-" + serial, Model: model, Serial: serial,
			Size: size, Rotation: 7200, Health: ok, Blocks: append([]system.Block{whole}, blocks...), Devices: []string{"/dev/" + dev}})
	}
	crypt := func(dev string, size uint64) system.Block {
		return system.Block{Device: "/dev/" + dev, Size: size, Usage: "crypto", FSType: "crypto_LUKS"}
	}
	add("sde", "ST8000VN004", "ZA1XXXX4", 8001563222016, crypt("sde1", 8001562000000))
	add("sdf", "ST8000VN004", "ZA1XXXX7", 8001563222016, crypt("sdf1", 8001562000000))
	add("sdg", "Crucial MX500 1TB", "MX5XXXX2", 1000204886016)
	demoState.drives(add)
	if !demoPlain() {
		for i, tb := range []uint64{8, 8, 4, 4, 4, 4, 2} { // the disks of demoArchives
			add("sd"+string(rune('m'+i)), "WD Red Plus", fmt.Sprintf("WXXXXX%02d", i+41), tb*1e12)
		}
	}
	return rep, err
}

// demoPlain: ALPHA_ADMIN_DEMO_PLAIN=1 is an ordinary home, close to the
// mock-ups: no archives and one thing to care about.
func demoPlain() bool { return os.Getenv("ALPHA_ADMIN_DEMO_PLAIN") != "" }

// demoPoolSizes is what the mount table would say, were the pools mounted.
var demoPoolSizes = map[string][2]uint64{"media": {3999e9, 512e9}, "safe": {7999e9, 5210e9}}

// demoWeb serves the demo: pools with sizes, and with ALPHA_ADMIN_DEMO_STATIC
// (the folder distro/admin/internal/webui/static) the pages and the strings
// from disk, so that an edit is seen after a reload. ALPHA_ADMIN_DEMO_FONT is
// a file of Inter (design/fonts).
func demoWeb(next http.Handler) http.Handler {
	if f := os.Getenv("ALPHA_ADMIN_DEMO_FONT"); f != "" {
		webui.FontFile = f
	}
	root := os.Getenv("ALPHA_ADMIN_DEMO_STATIC")
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/api/v1/storage" {
			demoStorageSizes(w, r, next)
			return
		}
		if root == "" || r.URL.Path != "/" && !strings.HasPrefix(r.URL.Path, webui.Prefix) || r.URL.Path == "/static/fonts/inter.ttf" {
			next.ServeHTTP(w, r)
			return
		}
		name := filepath.Clean("/" + strings.TrimPrefix(r.URL.Path, webui.Prefix))
		file := filepath.Join(root, name)
		if r.URL.Path == "/" {
			file = filepath.Join(root, "index.html")
		} else if s, ok := strings.CutPrefix(name, "/i18n/"); ok {
			file = filepath.Join(root, "../../../../i18n", s)
		}
		// The headers (the CSP among them) are those of the real server.
		rec := httptest.NewRecorder()
		next.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/", nil))
		for k, v := range rec.Header() {
			if k != "Content-Type" && k != "Content-Length" && k != "Etag" {
				w.Header()[k] = v
			}
		}
		b, err := os.ReadFile(file)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		ctype := map[string]string{".js": "text/javascript", ".css": "text/css", ".html": "text/html; charset=utf-8", ".svg": "image/svg+xml", ".json": "application/json"}
		w.Header().Set("Content-Type", ctype[filepath.Ext(file)])
		_, _ = w.Write(b)
	})
}

func demoStorageSizes(w http.ResponseWriter, r *http.Request, next http.Handler) {
	rec := httptest.NewRecorder()
	next.ServeHTTP(rec, r)
	body := rec.Body.Bytes()
	var v map[string]any
	if rec.Code == http.StatusOK && json.Unmarshal(body, &v) == nil {
		pools, _ := v["pools"].([]any)
		for _, x := range pools {
			p, _ := x.(map[string]any)
			if s, ok := demoPoolSizes[fmt.Sprint(p["name"])]; ok && p["mounted"] != true {
				p["mounted"], p["size"], p["free"] = true, s[0], s[1]
			}
		}
		v["can_encrypt"] = true
		// The members of its pools have no filesystems here, so they look free.
		if disks, ok := v["disks"].([]any); ok {
			v["disks"] = slices.DeleteFunc(disks, func(x any) bool {
				d, _ := x.(map[string]any)
				return !demoState.isFree(fmt.Sprint(d["device"]))
			})
		}
		body, _ = json.Marshal(v)
	}
	for k, h := range rec.Header() {
		w.Header()[k] = h
	}
	w.WriteHeader(rec.Code)
	_, _ = w.Write(body)
}

// demoRich is called by TestDemoServer only.
func demoRich(t *testing.T, e *env) {
	defer demoAccess(e, e.srv.Accounts)
	e.srv.Disks = demoDrives{e.srv.Disks}
	demoState = newDemoPools()
	unit := "[Unit]\nX-KinoluneCrypt=" + demoCrypt + "\nDescription=Storage pool safe (btrfs raid1/raid1)\n[Mount]\nWhat=/dev/disk/by-uuid/demo-safe\nWhere=/var/srv/pools/safe\n"
	if err := os.WriteFile(filepath.Join(storage.DefaultPaths.Units, "var-srv-pools-safe.mount"), []byte(unit), 0o644); err != nil {
		t.Fatal(err)
	}
	demoHome(e)
	demoFiles(t, e)
	folders := e.srv.Accounts.(*demoFolders)
	demoMedia(t, e)
	demoPeople(t, e)
	demoDisks(t, e, folders)
	demoSystem(t, e)
}

const demoCrypt = "0a1b2c3d4e5f"

// demoMedia is a media server at its door: three libraries, one of them with a
// folder that is closed, and seven films with drawn posters.
func demoMedia(t *testing.T, e *env) {
	films := []struct {
		title string
		year  int
		hue   string
	}{
		{"Night Harbour", 2024, "#3c5a73"}, {"Третий этаж", 2023, "#8a5a44"}, {"Paper Lanterns", 2022, "#a4463c"}, {"The Long Winter Road", 2025, "#55707a"},
		{"Тиша над озером", 2021, "#3f6b57"}, {"Signal from the North", 2026, "#4a4e78"}, {"Kitchen at Four", 2020, "#8c7a3d"},
	}
	day := func(n int) int64 { return time.Now().AddDate(0, 0, -n).UnixMilli() }
	scan := time.Time{}
	mux := http.NewServeMux()
	out := func(w http.ResponseWriter, v any) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(v)
	}
	mux.HandleFunc("GET /api/v1/libraries", func(w http.ResponseWriter, _ *http.Request) {
		out(w, map[string]any{"server_id": "demo", "libraries": []any{
			map[string]any{"id": 1, "name": "Фильмы и сериалы", "kind": "local", "movies": 412, "shows": 37},
			map[string]any{"id": 2, "name": "Home videos", "kind": "local", "movies": 86, "shows": 0},
			map[string]any{"id": 3, "name": "Music", "kind": "local", "movies": 0, "shows": 0}}})
	})
	mux.HandleFunc("GET /api/v1/libraries/status", func(w http.ResponseWriter, _ *http.Request) {
		lib := func(id int, name, folder, content string, files int, more map[string]any) map[string]any {
			m := map[string]any{"id": id, "name": name, "path": "/var/srv/media/media/" + folder, "kind": "local", "content": content, "managed": "api",
				"files": files, "last_scan_finished_ms": day(0) - 7_200_000, "last_error": nil, "closed_folders": 0, "closed_folder": nil, "open_command": nil, "closed_disk": false}
			for k, v := range more {
				m[k] = v
			}
			return m
		}
		var running any
		if time.Since(scan) < 12*time.Second {
			running = map[string]any{"library_id": 1, "stage": "reading", "files_found": 1204, "processed": int(time.Since(scan).Seconds() * 100), "total": 1204}
		}
		out(w, map[string]any{"scan": running, "queued_scans": 0, "metadata": nil, "last_metadata": nil, "metadata_enabled": true, "libraries": []any{
			lib(1, "Фильмы и сериалы", "films", "video", 1204, nil), lib(2, "Home videos", "home", "personal", 86, nil),
			lib(3, "Music", "music", "music", 5310, map[string]any{"closed_folders": 2, "closed_folder": "/var/srv/media/media/music/Live"})}})
	})
	mux.HandleFunc("POST /system/users/{name}/password-changed", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	mux.HandleFunc("POST /api/v1/libraries/scan", func(w http.ResponseWriter, _ *http.Request) {
		scan = time.Now()
		w.WriteHeader(http.StatusAccepted)
		out(w, map[string]any{})
	})
	mux.HandleFunc("GET /api/v1/items", func(w http.ResponseWriter, _ *http.Request) {
		items := []any{}
		for i, f := range films {
			items = append(items, map[string]any{"id": fmt.Sprintf("m%d", i+1), "kind": "movie", "title": f.title, "year": f.year, "library_id": 1,
				"path": f.title + ".mkv", "duration_ms": 6_300_000, "added_ms": day(i), "has_poster": i != 4, "has_backdrop": false, "versions": 1, "uid": fmt.Sprintf("demo:m%d", i+1)})
		}
		out(w, map[string]any{"total": 412, "offset": 0, "items": items})
	})
	mux.HandleFunc("GET /api/v1/items/{id}/images/poster", func(w http.ResponseWriter, r *http.Request) {
		var n int
		_, _ = fmt.Sscanf(r.PathValue("id"), "m%d", &n)
		if n < 1 || n > len(films) {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "image/svg+xml")
		fmt.Fprintf(w, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 360"><rect width="240" height="360" fill="%s"/><circle cx="%d" cy="130" r="58" fill="#fff" fill-opacity=".16"/><path d="M0 290l80-70 60 50 100-90v180H0z" fill="#000" fill-opacity=".3"/></svg>`, films[n-1].hue, 60+n*18)
	})
	demoAround(mux, out)

	dir, err := os.MkdirTemp("", "dmedia")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	ln, err := net.Listen("unix", filepath.Join(dir, "door"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() { _ = http.Serve(ln, mux) }()
	e.srv.Media = mediaproxy.New(filepath.Join(dir, "door"))
}
