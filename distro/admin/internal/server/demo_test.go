// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/metrics"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
)

// TestDemoServer is not a test: with ALPHA_ADMIN_DEMO=<addr> it serves the
// web interface on a fake system (fake D-Bus, update agent, root helper)
// until it is stopped, for design work on the admin (DIST-040). Sign in as
// anna / "correct horse". Plain HTTP: open it as http://localhost:<port>
// (an SSH tunnel), where browsers keep Secure cookies.
//
// ALPHA_ADMIN_DEMO_STATIC=<distro/admin/internal/webui/static> reads the pages
// and the strings from disk, ALPHA_ADMIN_DEMO_FONT=<InterVariable.ttf> gives the
// font (demoWeb), ALPHA_ADMIN_DEMO_PLAIN=1 has fewer things in it.
//
//	ALPHA_ADMIN_DEMO=127.0.0.1:8790 go test ./internal/server -run TestDemoServer -timeout 0
func TestDemoServer(t *testing.T) {
	addr := os.Getenv("ALPHA_ADMIN_DEMO")
	if addr == "" {
		t.Skip("ALPHA_ADMIN_DEMO is not set")
	}
	e := demoEnv(t)
	if !demoPlain() {
		// Only here: the fixtures of the console and its screens are made without them.
		store := e.srv.Notices
		_, _, _ = store.Add(notify.Notice{Key: "backup:d1d1d1d1d1", Code: notify.CodeBackupFailed, Level: notify.Critical,
			Params: map[string]string{"name": "Disk in the safe", "id": "d1d1d1d1d1", "reason": "full", "error": "restic: write data/3f: no space left on device (exit 1)"}})
		_, _, _ = store.Add(notify.Notice{Key: "clock", Code: notify.CodeClockWrong, Level: notify.Critical,
			Params: map[string]string{"now": "2029-12-24 10:00", "last": "2026-12-24"}})
		_, _, _ = store.Add(notify.Notice{Key: "floor:media", Code: notify.CodePoolFullOfFiles, Level: notify.Warning,
			Params: map[string]string{"pool": "media", "percent": "91"}})
		_, _, _ = store.Add(notify.Notice{Key: "key:b2b2b2b2b2", Code: notify.CodeBackupKeyWaits, Level: notify.Warning,
			Params: map[string]string{"name": "B2", "id": "b2b2b2b2b2"}})
		demoArchives(e)
	}
	if os.Getenv("ALPHA_ADMIN_DEMO_CONSOLE") == "" { // its script counts disks and pools
		demoRich(t, e)
	}
	web := demoWeb(e.srv)
	// Shorter than a minute for container-e2e.sh.
	if ttl, err := time.ParseDuration(os.Getenv("ALPHA_ADMIN_DEMO_ADDRESS_TTL")); err == nil {
		e.srv.Network.(*system.NetworkManager).AddressTTL = ttl
	}
	// The same demo for kinolune-console (DIST-039), on a unix socket.
	if sock := os.Getenv("ALPHA_ADMIN_DEMO_CONSOLE"); sock != "" {
		cln, err := net.Listen("unix", sock)
		if err != nil {
			t.Fatal(err)
		}
		defer cln.Close()
		// Log-ins and log-outs: container-e2e.sh counts them.
		e.srv.Log = slog.New(slog.NewTextHandler(os.Stdout, nil))
		go func() { _ = (&http.Server{Handler: e.srv, ConnContext: ConsoleConn}).Serve(cln) }()
		t.Logf("demo console socket %s", sock)
	}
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
		web.ServeHTTP(w, r)
	})))
}

// demoEnv is the fake system of the demo and of the console fixtures.
func demoEnv(t *testing.T) *env {
	e := newEnv(t)
	withAccounts(e)
	// The demo has one router; any other gateway shows the warnings.
	e.srv.Network.(*system.NetworkManager).Reach = func(_ context.Context, what, _, address string) (bool, error) {
		return what == "names" || address == "192.168.1.1", nil
	}
	store := &notify.Store{Dir: t.TempDir()}
	_, _, _ = store.Add(notify.Notice{Key: "smart:sdb", Code: notify.CodeSMART, Level: notify.Warning,
		Params: map[string]string{"disk": "sdb", "message": "Reallocated sectors: 24 (was 0)"}})
	_, _, _ = store.Add(notify.Notice{Key: "space:media", Code: notify.CodeSpaceLow, Level: notify.Warning,
		Params: map[string]string{"path": "/srv/media", "percent": "87", "free": "512 GB", "free_bytes": "512000000000"}})
	e.srv.Notices = store
	e.srv.Updates = updproxy.New(demoUpdated(t))
	e.srv.Metrics = demoMetrics()
	e.srv.Load = demoLoad()
	e.srv.Known = func(name string) bool { return name == "anna" || name == "boris" }
	for _, n := range []auth.Login{
		{Time: time.Now().Add(-40 * time.Hour), User: "anna", Addr: "192.168.1.14", Agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15"},
		{Time: time.Now().Add(-9 * time.Hour), User: "anna", Addr: "192.168.1.77", Agent: "Mozilla/5.0 (Linux; Android 16) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36", Failed: 7},
		{Time: time.Now().Add(-3 * time.Hour), User: "boris", Addr: "192.168.1.20", Agent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:146.0) Gecko/20100101 Firefox/146.0"},
	} {
		_ = e.srv.Logins.Add(n)
	}
	e.srv.Sessions.Create("boris", 1001, auth.RoleUser, "192.168.1.20", "", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:146.0) Gecko/20100101 Firefox/146.0")
	demoPool(t, e)
	demoJournal(t, e)
	return e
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
	state, current, next, prev := "available", "0.1.0-alpha.1+45.20261201.1", "0.1.0-alpha.1+45.20261218.1", "0.1.0-alpha.0+45.20261120.1"
	settings := map[string]any{"channel": "stable", "auto": "download", "window": "03:00-05:00"}
	checked := time.Now().Add(-2 * time.Hour)
	// A download stays "running" for a while, so the task dock shows a live operation.
	var opKind string
	var opStart time.Time
	const opFor = 25 * time.Second
	dep := func(v string) map[string]any { return map[string]any{"version": v, "digest": "sha256:" + v} }
	status := func() map[string]any {
		u := map[string]any{"state": state, "current_version": current, "pending_apply": false, "last_check": checked, "operation": nil,
			"rollout": map[string]any{"allowed": true, "notes": map[string]string{
				"ru": "Быстрее сканирование медиатеки. Исправлен звук по HDMI.", "en": "Faster library scans. HDMI audio fixed.",
				"uk": "Швидше сканування медіатеки. Виправлено звук через HDMI."}, "size": 734003200}}
		if opKind != "" && time.Since(opStart) < opFor {
			u["operation"] = map[string]any{"kind": opKind, "started_at": opStart, "auto": false, "progress": float64(time.Since(opStart)) / float64(opFor)}
		}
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
			opKind, opStart = "download", time.Now()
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

// demoPool lists one storage pool "media" (a mirror that lost a disk) by
// pointing the pool list at a temporary units directory. Its size is real
// only when the stand mounts something at /var/srv/pools/media.
func demoPool(t *testing.T, e *env) {
	units := t.TempDir()
	unit := "[Mount]\nWhat=/dev/disk/by-uuid/demo-media\nWhere=/var/srv/pools/media\n[Unit]\nDescription=Storage pool media (btrfs raid1/raid1)\n"
	if err := os.WriteFile(filepath.Join(units, "var-srv-pools-media.mount"), []byte(unit), 0o644); err != nil {
		t.Fatal(err)
	}
	old := storage.DefaultPaths
	storage.DefaultPaths.Units = units
	t.Cleanup(func() { storage.DefaultPaths = old })
	d := newDemoStorage()
	e.srv.Storage, e.srv.Backups = d, d
	e.srv.Apps = newDemoApps()
	if in := e.srv.Info.Install; in != nil {
		in.DataPool = &struct {
			Name       string `json:"name"`
			Mountpoint string `json:"mountpoint"`
			UUID       string `json:"uuid"`
		}{Name: "media", Mountpoint: "/var/srv/pools/media", UUID: "demo-media"}
	}
}

// demoStorage also plays the backup helper (DIST-027): versions and copies
// with state, so that the pages can be walked through.
type demoStorage struct {
	mu   sync.Mutex
	subs []snapshots.Subvolume
	bk   privhelper.BackupState
	arch *fakeArchives // only with demoArchives
}

func newDemoStorage() *demoStorage {
	now := time.Now().UTC().Truncate(time.Second)
	d := &demoStorage{}
	for _, sv := range snapshots.Subvolumes {
		x := snapshots.Subvolume{Pool: "media", Subvolume: sv, Policy: snapshots.DefaultPolicy(sv), Default: snapshots.DefaultPolicy(sv)}
		for i := range 9 {
			at := now.AddDate(0, 0, -i).Add(-40 * time.Minute)
			x.Snapshots = append(x.Snapshots, snapshots.Snapshot{ID: at.Format(snapshots.Layout), Time: at, Protected: x.Policy.Protected(at, now)})
		}
		d.subs = append(d.subs, x)
	}
	var copies []backup.Copy
	for i := range 6 {
		copies = append(copies, backup.Copy{ID: strings.Repeat(strconv.Itoa(i), 64), Time: now.AddDate(0, 0, -i).Add(-9 * time.Hour), Host: "kinolune",
			Files: 18402 - int64(i)*31, Bytes: 214e9 - int64(i)*4e8, Sources: []string{"users", "media/photos"}})
	}
	spec := backup.Spec{Name: "B2", Kind: backup.KindS3, Endpoint: "https://s3.example.com", Bucket: "home-backup", Prefix: "kinolune/kinolune",
		Sources: []string{"users", "media/photos"}, Every: backup.Daily, At: "03:00", Enabled: true}
	disk := spec
	disk.Name, disk.Kind, disk.Folder, disk.Every = "Disk in the safe", backup.KindUSB, "kinolune", backup.Weekly
	d.bk = privhelper.BackupState{NAS: "kinolune", Sources: []string{"users", "media/media", "media/photos"}, Restores: []backup.Restore{},
		Targets: []backup.View{
			{Target: backup.Target{ID: "b2b2b2b2b2", Spec: spec, Confirmed: true, Created: now.AddDate(0, -2, 0)},
				Status: backup.Status{Started: copies[0].Time, Success: copies[0].Time, Checked: copies[0].Time, DataChecked: copies[3].Time, Trial: copies[5].Time, Copies: copies}},
			{Target: backup.Target{ID: "d1d1d1d1d1", Spec: disk, Confirmed: true, Created: now.AddDate(0, -2, 0)},
				Status: backup.Status{Started: now.Add(-2 * time.Hour), Success: copies[4].Time, Checked: copies[4].Time, Trial: copies[4].Time, Error: backup.FailFull,
					Details: "restic: write data/3f: no space left on device (exit 1)", Copies: copies[4:]}},
		}}
	return d
}

func (d *demoStorage) target(id string) *backup.View {
	for i := range d.bk.Targets {
		if d.bk.Targets[i].ID == id {
			return &d.bk.Targets[i]
		}
	}
	return nil
}

func (d *demoStorage) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	var r privhelper.Response
	if req.ActorPassword == "wrong" {
		return r, privhelper.ErrDenied
	}
	if demoState != nil {
		if r, ok, err := demoState.do(req, d.arch); ok {
			return r, err
		}
	}
	if d.arch != nil && strings.HasPrefix(req.Op, "archive") {
		return d.arch.Do(req)
	}
	switch req.Op {
	case privhelper.OpPoolStatus:
		r.Health = map[string]storage.Health{"media": {
			State: storage.HealthDegraded, Rebuild: -1,
			Members: []storage.Member{{Device: "/dev/sdb1", Devid: 1, State: storage.MemberOK}, {Devid: 2, State: storage.MemberMissing}},
		}, "safe": {State: storage.HealthOK, Rebuild: -1,
			Members: []storage.Member{{Device: "/dev/sde1", Devid: 1, State: storage.MemberOK}, {Device: "/dev/sdf1", Devid: 2, State: storage.MemberOK}},
		}}
	case privhelper.OpSnapshots:
		r.Snapshots = d.subs
	case privhelper.OpSnapshotFiles:
		at := time.Now().AddDate(0, 0, -12).UTC()
		r.Files = &snapshots.Listing{Path: req.Path, Entries: []snapshots.Entry{
			{Name: "2025", Dir: true, Time: at, Now: "same"}, {Name: "2026", Dir: true, Time: at, Now: "same"},
			{Name: "budget.xlsx", Size: 48123, Time: at, Now: "changed"}, {Name: "letter.odt", Size: 20480, Time: at, Now: "missing"},
			{Name: "sea.jpg", Size: 5242880, Time: at, Now: "same"}}}
	case privhelper.OpSnapshotRestore:
		r.Done = req.Path
		if req.Replace {
			r.Kept = req.Path + " (kept 2026-12-24 10-00)"
		}
	case privhelper.OpBackups:
		st := d.bk
		r.Backups = &st
	case privhelper.OpBackupCreate:
		v := backup.View{Target: backup.Target{ID: "c3c3c3c3c3", Spec: *req.Backup.Spec, Created: time.Now()}, Status: backup.Status{Copies: []backup.Copy{}}}
		if v.Kind == backup.KindUSB {
			v.Folder = "kinolune"
		} else if v.Kind == backup.KindSFTP {
			v.Warnings = []string{backup.WarnCanDeleteAll}
		}
		d.bk.Targets = append(d.bk.Targets, v)
		r.Backup, r.RecoveryKey = &v, "KINO-LUNE-DEMO-ONLY-NOTA-REAL-KEY2"
	case privhelper.OpBackupHost:
		r.Host = &backup.OtherHost{HostKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl",
			Fingerprint: "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU", PublicKey: "ssh-ed25519 AAAAC3NzaDemoOnlyNotARealKey kinolune-backup"}
	case privhelper.OpBackupConfirm:
		if !strings.EqualFold(req.Backup.Key, "KEY2") {
			return r, fmt.Errorf("%w: this is not the last group of the key", privhelper.ErrBadRequest)
		}
		if t := d.target(req.Backup.ID); t != nil {
			t.Confirmed, t.Pending = true, nil
		}
	case privhelper.OpBackupRenew:
		if t := d.target(req.Backup.ID); t != nil {
			t.Pending = &backup.PendingKey{ID: "new", Since: time.Now()}
		}
		r.RecoveryKey = "KINO-LUNE-DEMO-ONLY-NOTA-REAL-KEY2"
	case privhelper.OpBackupRun:
		if t := d.target(req.Backup.ID); t != nil {
			t.Status.Running, t.Status.Phase, t.Status.Percent = true, "backup", 0.31
		}
	case privhelper.OpBackupStop:
		if t := d.target(req.Backup.ID); t != nil {
			t.Status.Running, t.Status.Error, t.Status.Details = false, backup.FailCanceled, ""
		}
	case privhelper.OpBackupScan:
		r.Folders = []string{"old-server", "kinolune"}
	case privhelper.OpBackupConnect:
		v := backup.View{Target: backup.Target{ID: "d4d4d4d4d4", Spec: *req.Backup.Spec, Confirmed: true, Created: time.Now()}, Status: d.bk.Targets[0].Status}
		d.bk.Targets = append(d.bk.Targets, v)
		r.Backup = &v
	case privhelper.OpBackupInspect:
		r.Inspection = &backup.Inspection{Copy: d.bk.Targets[0].Status.Copies[0], Missing: []backup.Person{{Name: "boris"}}}
	case privhelper.OpBackupRestore:
		x := *req.Backup.Restore
		x.ID, x.Name, x.State, x.Percent, x.Started = "a4a4a4a4a4", "B2", "running", 0.42, time.Now()
		d.bk.Restores = append(d.bk.Restores, x)
		r.Restore = &x
	}
	return r, nil
}

// demoJournal is a journalctl stand-in: a few lines of a media server's
// log, one warning and one error, in journalctl's JSON output.
func demoJournal(t *testing.T, e *env) {
	sd, ok := e.srv.Services.(*system.Systemd)
	if !ok {
		return
	}
	now := time.Now()
	lines := []struct {
		ago  time.Duration
		prio int
		msg  string
	}{
		{50 * time.Minute, 6, "Started media server."},
		{49 * time.Minute, 6, "Library scan started: 1 204 items"},
		{41 * time.Minute, 4, "Slow disk read on /var/srv/media: 2.4 s"},
		{40 * time.Minute, 6, "Library scan finished in 9 min"},
		{12 * time.Minute, 3, "Transcoder exited with code 1, retrying"},
		{11 * time.Minute, 6, "Playback started: client 192.0.2.10"},
	}
	var out []byte
	for _, l := range lines {
		b, _ := json.Marshal(map[string]string{"MESSAGE": l.msg, "PRIORITY": strconv.Itoa(l.prio), "_PID": "1234",
			"__REALTIME_TIMESTAMP": strconv.FormatInt(now.Add(-l.ago).UnixMicro(), 10)})
		out = append(append(out, b...), '\n')
	}
	dir := t.TempDir()
	data := filepath.Join(dir, "journal.json")
	bin := filepath.Join(dir, "journalctl")
	if os.WriteFile(data, out, 0o644) != nil || os.WriteFile(bin, []byte("#!/bin/sh\ncat "+data+"\n"), 0o755) != nil {
		return
	}
	sd.Journalctl = bin
}

// demoLoad is a day of a home server: a film in the evening, photos that an
// app looks through at night, an app that was put in at noon.
func demoLoad() *metrics.Load {
	l := &metrics.Load{}
	now := time.Now().Truncate(time.Minute)
	var pts []metrics.LoadPoint
	for i := 0; i < 24*60; i++ {
		at := now.Add(time.Duration(i-24*60) * time.Minute)
		h := float64(at.Hour()) + float64(at.Minute())/60
		wave := 0.5 + 0.5*math.Sin(float64(i)/37)
		film, photos := 0.0, 0.0
		if h >= 19 && h < 22.5 {
			film = 1
		}
		if h >= 2 && h < 4 {
			photos = 1
		}
		use := map[string]metrics.Use{
			metrics.GroupMedia:  {CPU: 0.01 + film*(0.04+0.03*wave), Memory: uint64((0.4 + 0.7*film) * 1e9), Cache: uint64(film * 2e9)},
			metrics.GroupFiles:  {CPU: 0.004 + 0.01*wave, Memory: 9e7, Cache: 6e8},
			metrics.GroupSystem: {CPU: 0.02 + 0.01*wave, Memory: uint64((1.1 + 0.1*wave) * 1e9)},
			"app:immich":        {CPU: 0.01 + 0.45*photos, Memory: uint64((1.3 + 1.2*photos) * 1e9), Cache: 4e8},
		}
		if i > 12*60 {
			use["app:nextcloud"] = metrics.Use{CPU: 0.015 * wave, Memory: 776e6, Cache: 2e8}
		}
		pts = append(pts, metrics.LoadPoint{T: at.Unix(), Temp: math.Round(41 + 9*film + 21*photos + 2*wave), Use: use})
	}
	l.Seed(pts)
	return l
}
