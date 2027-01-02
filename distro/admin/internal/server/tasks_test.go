// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
	"github.com/DenisHumen/kinolune/distro/i18n"
)

// Every changing route is a task or is said not to be one; every kind has
// words and is in the description of the API.
func TestEveryChangeIsInTheHistory(t *testing.T) {
	src, err := os.ReadFile("server.go")
	if err != nil {
		t.Fatal(err)
	}
	seen := map[string]bool{}
	for _, m := range regexp.MustCompile(`m\.HandleFunc\("((?:POST|PUT|DELETE|PATCH) [^"]+)"`).FindAllStringSubmatch(string(src), -1) {
		seen[m[1]] = true
		if _, ok := taskOf[m[1]]; ok == slices.Contains(noTask, m[1]) {
			t.Errorf("%s: must be in exactly one of taskOf and noTask", m[1])
		}
	}
	kinds := []string{"scrub", "archive_restore", "update_planned", "update_cancel", "disk_check_full"}
	for r, rule := range taskOf {
		if i := strings.Index(r, "{action} "); i > 0 {
			r = r[:i+len("{action}")]
		}
		if !seen[r] {
			t.Errorf("%s: no such route", r)
		}
		kinds = append(kinds, rule.kind)
	}
	for _, k := range updateTasks {
		kinds = append(kinds, k)
	}
	_, enum, _ := strings.Cut(string(openAPI), "    Task:\n")
	enum, _, _ = strings.Cut(enum, "object:")
	for _, k := range kinds {
		for _, l := range []string{"ru", "en", "uk"} {
			if d, _ := i18n.Load(l); !d.Has("task.k." + k) {
				t.Errorf("%s: no words in %s", k, l)
			}
		}
		if !regexp.MustCompile(`\b` + k + `\b`).MatchString(enum) {
			t.Errorf("%s is not in the API", k)
		}
	}
}

func history(t *testing.T, e *env) *tasks.Store {
	s := &tasks.Store{Dir: t.TempDir(), Live: t.TempDir(), Every: 5 * time.Millisecond}
	e.srv.Tasks = s
	return s
}

func TestTaskAPI(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	s := history(t, e)
	c := e.admin()
	want(t, c.do("PUT", "/api/v1/ssh", map[string]any{"enabled": true}), 200, "")
	want(t, c.do("POST", "/api/v1/users", map[string]any{"username": "dina", "password": "Dina-pass-1", "admin_password": "correct horse"}), 201, "")
	if x := find(c.do("GET", "/api/v1/tasks", nil).body["tasks"].([]any), "user_create"); x["object"] != "dina" {
		t.Errorf("who was added: %v", x)
	}
	// Refused at once: nothing was begun.
	want(t, c.do("PUT", "/api/v1/ssh", map[string]any{}), 400, "bad_request")
	// A job of the server, seen from any browser and stopped there.
	done := make(chan error, 1)
	go func() {
		done <- s.Run(t.Context(), "", tasks.Task{Kind: "scrub", CanStop: true}, func(context.Context) float64 { return 0.5 }, func(ctx context.Context) error {
			<-ctx.Done()
			return ctx.Err()
		})
	}()
	var l []any
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
		if l = c.do("GET", "/api/v1/tasks", nil).body["tasks"].([]any); len(l) == 3 && find(l, "scrub")["progress"] != nil {
			break
		}
	}
	x, ssh := find(l, "scrub"), find(l, "ssh")
	if len(l) != 3 || x["state"] != "running" || x["progress"] != 0.5 || x["can_stop"] != true || x["user"] != nil {
		t.Fatalf("%v", l)
	}
	if ssh["state"] != "ok" || ssh["user"] != "anna" || ssh["end"] == nil || ssh["boot"] != nil {
		t.Errorf("%v", ssh)
	}
	want(t, c.do("POST", "/api/v1/tasks/"+ssh["id"].(string)+"/stop", nil), 409, "conflict")
	want(t, c.do("POST", "/api/v1/tasks/"+x["id"].(string)+"/stop", nil), 202, "")
	if err := <-done; err == nil {
		t.Error("not stopped")
	}
	if x = find(c.do("GET", "/api/v1/tasks", nil).body["tasks"].([]any), "scrub"); x["state"] != "stopped" {
		t.Errorf("%v", x)
	}
}

func find(l []any, kind string) map[string]any {
	for _, x := range l {
		if m := x.(map[string]any); m["kind"] == kind {
			return m
		}
	}
	return map[string]any{}
}

func TestTaskOfAnUpdate(t *testing.T) {
	updateEvery = 5 * time.Millisecond
	e := newEnv(t)
	s := history(t, e)
	c := e.admin()
	r := c.do("POST", "/api/v1/system/update/check", nil)
	if r.code >= 300 {
		t.Fatalf("%d %s", r.code, r.raw)
	}
	for end := time.Now().Add(20 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		l, err := s.List()
		if err != nil || len(l) != 1 || l[0].Kind != "update_check" || l[0].User != "anna" {
			t.Fatalf("%+v %v", l, err)
		}
		if l[0].State != tasks.Running {
			break
		}
		if time.Now().After(end) {
			t.Fatal("it runs for ever")
		}
	}
}

// Why a task failed is kept by the code too: the pages say it in the language
// of the person.
func TestTaskKeepsTheCode(t *testing.T) {
	s := &Server{Tasks: &tasks.Store{Dir: t.TempDir(), Live: t.TempDir()}}
	s.runTask(httptest.NewRecorder(), tasks.Task{Kind: "ssh"}, "", func(w http.ResponseWriter) {
		writeError(w, http.StatusBadGateway, "pool_full", "no space left")
	})
	l, err := s.Tasks.List()
	if err != nil || len(l) != 1 || l[0].State != tasks.Failed || l[0].Code != "pool_full" || l[0].Error != "no space left" {
		t.Fatalf("%+v %v", l, err)
	}
}
