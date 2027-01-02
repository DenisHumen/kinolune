// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// demoPeople: the history of tasks with every end there is, work that runs and
// can be stopped, computers that are connected, and the first steps.
// An empty history and the first day are answers of tests/shots/people2.json.
func demoPeople(t *testing.T, e *env) {
	e.srv.FirstSteps = filepath.Join(t.TempDir(), "first-steps.json")
	e.srv.Accounts = &demoComputers{Accounts: e.srv.Accounts, ended: map[string]time.Time{}}
	s := &tasks.Store{Dir: t.TempDir(), Live: t.TempDir(), Every: time.Second}
	e.srv.Tasks = s
	demoHistory(t, s.Dir)

	run := func(x tasks.Task, took time.Duration, ahead float64) {
		go func() {
			begun := time.Now()
			x.Start = begun.Add(-time.Duration(ahead * float64(took))).UTC()
			share := func(context.Context) float64 { return min(ahead+float64(time.Since(begun))/float64(took), 0.99) }
			_ = s.Run(t.Context(), "", x, share, func(ctx context.Context) error {
				select {
				case <-ctx.Done():
					return context.Cause(ctx)
				case <-time.After(time.Duration((1 - ahead) * float64(took))):
					return nil
				}
			})
		}()
	}
	run(tasks.Task{Kind: "backup", Object: "Семья", CanStop: true}, 3*time.Hour, 0.64)
	if !demoPlain() {
		run(tasks.Task{Kind: "scrub", CanStop: true}, 9*time.Hour, 0.12)
		run(tasks.Task{Kind: "disk_erase", Object: "WD40EFRX …XXXX", User: "anna", CanStop: true}, 11*time.Hour, 0.31)
	}
}

// demoHistory writes half a year of an ordinary home, and in the rich demo a
// few bad days.
func demoHistory(t *testing.T, dir string) {
	var l []tasks.Task
	now := time.Now().UTC().Truncate(time.Second)
	add := func(kind, object, user string, ago, took time.Duration, state, why string) {
		start := now.Add(-ago)
		end := start.Add(took)
		l = append(l, tasks.Task{ID: fmt.Sprintf("%016x", len(l)+1), Kind: kind, Object: object, User: user, Start: start, End: &end, State: state, Error: why})
	}
	day := 24 * time.Hour
	for i := 60; i > 1; i-- {
		add("backup", "Семья", "", time.Duration(i)*day, 14*time.Minute, tasks.OK, "")
	}
	add("pool_create", "media", "anna", 40*day, 50*time.Second, tasks.OK, "")
	add("user_create", "boris", "anna", 39*day, 2*time.Second, tasks.OK, "")
	add("folder_create", "Семейные фото", "anna", 39*day, time.Second, tasks.OK, "")
	add("app_install", "Immich", "anna", 30*day, 4*time.Minute, tasks.OK, "")
	add("disk_check", "WD40EFRX …XXXX", "", 8*day, 7*time.Hour, tasks.OK, "")
	add("folder_move", "Документи", "anna", 3*day, 95*time.Minute, tasks.Stopped, "")
	add("user_folders", "olha", "anna", 27*time.Hour, time.Second, tasks.OK, "")
	add("service_restart", "smb.service", "anna", 26*time.Hour, 3*time.Second, tasks.OK, "")
	if !demoPlain() {
		add("update_download", "", "", 25*time.Hour, 12*time.Minute, tasks.Cut, "")
		add("archive_sync", "cinema", "", 9*time.Hour, 41*time.Minute, tasks.OK, "")
		add("app_update", "Paperless-ngx", "boris", 6*time.Hour, 2*time.Minute, tasks.Failed, "podman pull docker.io/paperlessngx/paperless-ngx:2.14: reading manifest: connection reset by peer")
		add("user_password", "a-very-long-user-name-with-dashes-32", "anna", 5*time.Hour, 2*time.Second, tasks.OK, "")
	}
	add("firewall", "media", "anna", 3*time.Hour, time.Second, tasks.OK, "")
	add("update_check", "", "anna", 100*time.Minute, 9*time.Second, tasks.OK, "")
	b, err := json.Marshal(l)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "tasks.json"), b, 0o600); err != nil {
		t.Fatal(err)
	}
}

// demoComputers: who has the folders open. The computer that keeps the
// password is back half a minute after the sign-out, as in life.
type demoComputers struct {
	Accounts
	mu    sync.Mutex
	ended map[string]time.Time
}

func (d *demoComputers) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	since := func(ago time.Duration) *time.Time { x := time.Now().Add(-ago).UTC().Truncate(time.Second); return &x }
	switch req.Op {
	case privhelper.OpUserSMB:
		time.Sleep(200 * time.Millisecond)
		d.mu.Lock()
		ended, gone := d.ended[req.User]
		d.mu.Unlock()
		if gone && time.Since(ended) < 30*time.Second {
			return privhelper.Response{OK: true}, nil
		}
		var l []privhelper.SMBClient
		switch req.User {
		case "anna":
			l = []privhelper.SMBClient{{User: "anna", Addr: "192.168.1.14", Name: "anna-laptop", Since: since(40 * time.Minute), Folders: []string{"Media", "Документи"}}}
		case "boris":
			l = []privhelper.SMBClient{{User: "boris", Addr: "192.168.1.20", Name: "boris-pc", Since: since(2 * time.Hour), Folders: []string{"Media"}}, {User: "boris", Addr: "192.168.1.143"}}
		case "olha":
			l = []privhelper.SMBClient{{User: "olha", Addr: "fe80::aede:48ff:fe00:1122", Name: "DESKTOP-OF-OLHA-VIKTORIIA-IN-THE-LIVING-ROOM", Since: since(51 * time.Hour), Folders: []string{"Media", "Документи", "Семейные фото", "olha"}}}
		}
		return privhelper.Response{OK: true, SMB: l}, nil
	case privhelper.OpUserSMBEnd:
		time.Sleep(300 * time.Millisecond)
		d.mu.Lock()
		d.ended[req.User] = time.Now()
		d.mu.Unlock()
	case privhelper.OpUserFolders:
		time.Sleep(500 * time.Millisecond) // the real one rewrites the settings of Samba
	}
	return d.Accounts.Do(ctx, req)
}

// The demo itself is no test: this one sees that its history reads well.
func TestDemoPeople(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	demoPeople(t, e)
	c := e.admin()
	r := c.do("GET", "/api/v1/tasks", nil)
	want(t, r, 200, "")
	if n := len(r.body["tasks"].([]any)); n < 60 {
		t.Errorf("%d tasks", n)
	}
	r = c.do("GET", "/api/v1/users/boris/computers", nil)
	want(t, r, http.StatusOK, "")
	if !strings.Contains(r.raw, "boris-pc") {
		t.Error(r.raw)
	}
}
