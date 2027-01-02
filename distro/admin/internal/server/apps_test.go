// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"fmt"
	"log/slog"
	"regexp"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

func TestAppsAPI(t *testing.T) {
	e := newEnv(t)
	var log bytes.Buffer
	e.srv.Log = slog.New(slog.NewTextHandler(&log, nil))
	c := e.admin()
	want(t, c.do("GET", "/api/v1/apps", nil), 503, "unavailable")
	f := &fakeHelper{resp: privhelper.Response{App: &apps.App{ID: "notes"}}}
	e.srv.Apps = f
	want(t, c.do("GET", "/api/v1/apps", nil), 200, "")
	want(t, e.client().do("GET", "/api/v1/apps", nil), 401, "unauthorized")
	r := c.do("GET", "/api/v1/apps/catalog", nil)
	want(t, r, 200, "")
	if l, _ := r.body["apps"].([]any); len(l) < 10 {
		t.Fatalf("%s", r.raw)
	}

	// Compose: what it says, what it asks for, and text that is no Compose.
	r = c.do("POST", "/api/v1/apps/compose", map[string]any{"text": "services:\n  web:\n    image: docker.io/library/nginx:1\n    environment:\n      TOKEN: ${TOKEN:?}\n"})
	want(t, r, 200, "")
	if a, _ := r.body["asks"].([]any); len(a) != 1 || a[0] != "TOKEN" {
		t.Fatalf("%s", r.raw)
	}
	if r = c.do("POST", "/api/v1/apps/compose", map[string]any{"text": "services:\n  web:\n    image: nginx\n    ports: [\"22:22\"]\n"}); !strings.Contains(r.raw, "port_system") {
		t.Fatalf("%s", r.raw)
	}
	want(t, c.do("POST", "/api/v1/apps/compose", map[string]any{"text": "a: [b"}), 400, "not_compose")
	if f.last.Op != privhelper.OpApps {
		t.Fatal("reading a file must not reach the helper")
	}

	// The form back into the text: the comment stays.
	src := "services:\n  web:\n    image: docker.io/library/nginx:1 # mine\n"
	form := map[string]any{"services": []any{map[string]any{"name": "web", "image": "docker.io/library/nginx:2"}}}
	r = c.do("POST", "/api/v1/apps/compose/text", map[string]any{"text": src, "app": form})
	want(t, r, 200, "")
	if r.body["whole"] != true || r.body["text"] != strings.Replace(src, "nginx:1", "nginx:2", 1) {
		t.Fatalf("%s", r.raw)
	}
	f.resp = privhelper.Response{App: &apps.App{ID: "notes", Source: src, Services: []apps.Service{{Name: "web", Image: "docker.io/library/nginx:3"}}}}
	r = c.do("GET", "/api/v1/apps/notes/compose", nil)
	want(t, r, 200, "")
	if f.last.Op != privhelper.OpApp || r.body["text"] != strings.Replace(src, "nginx:1", "nginx:3", 1) {
		t.Fatalf("%s", r.raw)
	}
	want(t, c.do("GET", "/api/v1/apps/-rf/compose", nil), 404, "not_found")
	f.resp = privhelper.Response{App: &apps.App{ID: "notes"}}

	// Installing: from the catalog, a record, and data that was left.
	want(t, c.do("POST", "/api/v1/apps", map[string]any{"pool": "tank"}), 400, "bad_request")
	want(t, c.do("POST", "/api/v1/apps", map[string]any{"pool": "tank", "catalog": "no-such"}), 404, "not_found")
	want(t, c.do("POST", "/api/v1/apps", map[string]any{"pool": "tank", "catalog": "uptime-kuma", "title": "Мои сайты"}), 202, "")
	if q := f.last.App; f.last.Op != privhelper.OpAppInstall || q.App.Catalog != "uptime-kuma" || q.App.Pool != "tank" || q.App.Title != "Мои сайты" {
		t.Fatalf("%+v", f.last.App)
	}
	want(t, c.do("POST", "/api/v1/apps", map[string]any{"pool": "tank", "catalog": "uptime-kuma", "port": 3100, "memory": 1 << 29}), 202, "")
	if a := f.last.App.App; a.Web.Port != 3100 || a.Services[0].Ports[0].Host != 3100 || a.Services[0].Memory != 1<<29 {
		t.Fatalf("%+v", a)
	}
	own := map[string]any{"source": "services:\n  web: # page\n    image: docker.io/library/nginx:1\n    environment:\n      KEY: top-secret\n", "title": "Mine", "catalog": "immich", "pool": "other", "services": []any{map[string]any{"name": "web", "image": "docker.io/library/nginx:1",
		"env": []any{map[string]any{"name": "KEY", "value": "top-secret", "secret": true}}}}}
	want(t, c.do("POST", "/api/v1/apps", map[string]any{"pool": "tank", "app": own}), 202, "")
	if q := f.last.App; q.App.Catalog != "" || q.App.Pool != "tank" || q.App.Services[0].Env[0].Value != "top-secret" {
		t.Fatalf("a person's own app must not pass for one of the catalog: %+v", q.App)
	} else if !strings.Contains(q.App.Source, "# page") || strings.Contains(q.App.Source, "top-secret") {
		t.Fatalf("the kept text: %s", q.App.Source)
	}
	want(t, c.do("POST", "/api/v1/apps", map[string]any{"pool": "tank", "left": "notes"}), 202, "")
	if f.last.Op != privhelper.OpAppAdopt || f.last.App.ID != "notes" || f.last.App.Pool != "tank" {
		t.Fatalf("%+v", f.last)
	}

	for action, op := range map[string]string{"start": privhelper.OpAppPower, "stop": privhelper.OpAppPower, "autostart": privhelper.OpAppAutostart,
		"update": privhelper.OpAppUpdate, "undo": privhelper.OpAppUndo, "move": privhelper.OpAppMove} {
		want(t, c.do("POST", "/api/v1/apps/notes/"+action, map[string]any{"pool": "two"}), 202, "")
		if f.last.Op != op || f.last.App.ID != "notes" || f.last.App.On != (action == "start") || (action == "move") != (f.last.App.Pool == "two") {
			t.Fatalf("%s: %+v", action, f.last.App)
		}
	}
	want(t, c.do("POST", "/api/v1/apps/notes/explode", map[string]any{}), 404, "not_found")
	want(t, c.do("POST", "/api/v1/apps/-rf/start", map[string]any{}), 404, "not_found")
	want(t, c.do("PUT", "/api/v1/apps/notes", own), 202, "")
	if f.last.Op != privhelper.OpAppSet || f.last.App.ID != "notes" {
		t.Fatalf("%+v", f.last)
	}

	// Passwords and erasing need the administrator's password; removing does not.
	f.resp.Secrets = map[string]string{"web/KEY": "top-secret"}
	want(t, c.do("POST", "/api/v1/apps/notes/secrets", map[string]any{}), 400, "bad_request")
	r = c.do("POST", "/api/v1/apps/notes/secrets", map[string]any{"admin_password": "pw"})
	want(t, r, 200, "")
	if f.last.ActorPassword != "pw" || !strings.Contains(r.raw, "top-secret") {
		t.Fatalf("%s", r.raw)
	}
	want(t, c.do("DELETE", "/api/v1/apps/notes", map[string]any{}), 202, "")
	if f.last.Erase {
		t.Fatal("data is erased without being asked")
	}
	want(t, c.do("DELETE", "/api/v1/apps/notes", map[string]any{"erase_data": true}), 400, "bad_request")
	want(t, c.do("DELETE", "/api/v1/apps/notes", map[string]any{"erase_data": true, "admin_password": "pw"}), 202, "")
	if !f.last.Erase {
		t.Fatalf("%+v", f.last)
	}

	want(t, c.do("GET", "/api/v1/apps/notes/log?service=web&lines=50", nil), 200, "")
	if f.last.App.Service != "web" || f.last.App.Lines != 50 {
		t.Fatalf("%+v", f.last.App)
	}

	// What to change, and why not now.
	f.resp = privhelper.Response{Problems: []apps.Problem{{Where: "services.web.ports.0", Code: "port_taken", Value: "80", Fatal: true}}}
	r = c.do("PUT", "/api/v1/apps/notes", own)
	want(t, r, 422, "problems")
	if !strings.Contains(r.raw, "port_taken") {
		t.Fatalf("%s", r.raw)
	}
	f.err = fmt.Errorf("%w: busy", privhelper.ErrConflict)
	r = c.do("POST", "/api/v1/apps/notes/update", map[string]any{})
	want(t, r, 409, "conflict")
	if r.body["message"] != "busy" {
		t.Fatalf("%s", r.raw)
	}

	if l := log.String(); !strings.Contains(l, "app_install") || !strings.Contains(l, "target=notes") || strings.Contains(l, "top-secret") || strings.Contains(l, "pw") {
		t.Fatalf("the log: %s", l)
	}
}

// Every route is described.
func TestOpenAPICoversApps(t *testing.T) {
	doc := string(OpenAPI())
	for _, p := range []string{"/api/v1/apps", "/api/v1/apps/catalog", "/api/v1/apps/compose", "/api/v1/apps/compose/text", "/api/v1/apps/{id}/compose", "/api/v1/apps/{id}", "/api/v1/apps/{id}/{action}", "/api/v1/apps/{id}/log"} {
		if !regexp.MustCompile(`(?m)^  ` + regexp.QuoteMeta(p) + `:$`).MatchString(doc) {
			t.Errorf("openapi.yaml lacks %s", p)
		}
	}
}
