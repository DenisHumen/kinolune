// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"cmp"
	"context"
	"fmt"
	"log/slog"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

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

// demoApps plays the helper for the demo server: work takes a few seconds.
type demoApps struct {
	mu    sync.Mutex
	list  []apps.View
	left  []apps.Left
	until map[string]time.Time
}

func newDemoApps() *demoApps {
	d := &demoApps{until: map[string]time.Time{}, left: []apps.Left{{Pool: "media", ID: "kavita", Title: "Kavita", Catalog: "kavita", Created: time.Now().AddDate(0, -2, 0)}}}
	add := func(id, state string, mem int64, change func(*apps.View)) {
		e, err := apps.Find(id)
		if err != nil {
			panic(err)
		}
		folders := map[string]string{}
		for name := range e.Folders {
			folders[name] = "/var/srv/media/media/" + name
		}
		c, err := e.Make(folders, 0)
		if err != nil {
			panic(err)
		}
		a := c.App.Hide()
		a.ID, a.Pool, a.Catalog, a.Autostart, a.Created = id, "media", id, true, time.Now().AddDate(0, -1, 0)
		v := apps.View{App: a, Status: apps.Status{State: state, Memory: mem, CPU: int64(time.Hour), Services: map[string]apps.ServiceStatus{}}}
		for _, s := range a.Services {
			v.Status.Services[s.Name] = apps.ServiceStatus{State: state, Memory: mem / int64(len(a.Services))}
		}
		if change != nil {
			change(&v)
		}
		d.list = append(d.list, v)
	}
	add("immich", "running", 2_900<<20, func(v *apps.View) { v.Newer = true })
	add("nextcloud", "running", 740<<20, func(v *apps.View) {
		v.Before, v.BeforeAt = map[string]string{"app": "sha256:0"}, time.Now().Add(-20*time.Hour)
	})
	add("qbittorrent", "stopped", 0, func(v *apps.View) { v.Stopped = true })
	add("paperless", "restarting", 90<<20, func(v *apps.View) {
		v.Error, v.Detail = "start", "redis.exceptions.ConnectionError: Error 111 connecting to cache:6379. Connection refused."
	})
	return d
}

func (d *demoApps) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	now := time.Now()
	d.list = slices.DeleteFunc(d.list, func(v apps.View) bool {
		return v.Phase == "removing" && now.After(d.until[v.ID])
	})
	for i := range d.list {
		if v := &d.list[i]; v.Phase != "" && now.After(d.until[v.ID]) {
			if v.Phase == "updating" {
				v.Before, v.BeforeAt, v.Newer = map[string]string{"app": "sha256:0"}, now, false
			}
			v.Pool, v.MoveTo = cmp.Or(v.MoveTo, v.Pool), ""
			v.Phase, v.Error, v.Detail, v.Done, v.Of, v.Status.State = "", "", "", 0, 0, "running"
		}
	}
	if req.Op == privhelper.OpApps {
		return privhelper.Response{Apps: &privhelper.AppState{Apps: slices.Clone(d.list), Left: d.left}}, nil
	}
	if req.ActorPassword == "wrong" {
		return privhelper.Response{}, privhelper.ErrDenied
	}
	q := req.App
	work := func(v *apps.View, phase string) {
		v.Phase, v.Of, d.until[v.ID] = phase, len(v.Services), now.Add(8*time.Second)
	}
	switch req.Op {
	case privhelper.OpAppAdopt:
		e, err := apps.Find(q.ID)
		if err != nil {
			return privhelper.Response{}, privhelper.ErrNotFound
		}
		c, err := e.Make(nil, 0)
		if err != nil {
			return privhelper.Response{}, err
		}
		d.left = nil
		q.App = &c.App
		q.App.Pool, q.App.Catalog = q.Pool, q.ID
		fallthrough
	case privhelper.OpAppInstall:
		v := apps.View{App: q.App.Hide(), Status: apps.Status{State: "starting", Services: map[string]apps.ServiceStatus{}}}
		v.ID, v.Autostart, v.Created = apps.MakeID(v.Title, func(id string) bool {
			return slices.ContainsFunc(d.list, func(o apps.View) bool { return o.ID == id })
		}), true, now
		work(&v, "installing")
		d.list = append(d.list, v)
		return privhelper.Response{App: &v.App}, nil
	}
	i := slices.IndexFunc(d.list, func(v apps.View) bool { return v.ID == q.ID })
	if i < 0 {
		return privhelper.Response{}, privhelper.ErrNotFound
	}
	v := &d.list[i]
	if v.Phase != "" && req.Op != privhelper.OpAppLogs {
		return privhelper.Response{}, fmt.Errorf("%w: busy", privhelper.ErrConflict)
	}
	switch req.Op {
	case privhelper.OpAppPower:
		v.Stopped, v.Status.State = !q.On, map[bool]string{true: "running", false: "stopped"}[q.On]
	case privhelper.OpAppAutostart:
		v.Autostart = q.On
	case privhelper.OpAppUpdate:
		work(v, "updating")
	case privhelper.OpAppUndo:
		v.Before = nil
		work(v, "undoing")
	case privhelper.OpAppMove:
		v.MoveTo = q.Pool
		work(v, "moving")
	case privhelper.OpAppSet:
		q.App.ID, q.App.Created = v.ID, v.Created
		v.App = q.App.Hide()
		work(v, "installing")
	case privhelper.OpAppRemove:
		if !req.Erase {
			d.left = append(d.left, apps.Left{Pool: v.Pool, ID: v.ID, Title: v.Title, Catalog: v.Catalog, Created: v.Created})
		}
		work(v, "removing")
		return privhelper.Response{}, nil
	case privhelper.OpApp: // as it is
	case privhelper.OpAppSecrets:
		return privhelper.Response{Secrets: map[string]string{"database/POSTGRES_PASSWORD": "demo-only-password"}}, nil
	case privhelper.OpAppLogs:
		var l []apps.Line
		for n := range 30 {
			s := v.Services[n%len(v.Services)].Name
			l = append(l, apps.Line{At: now.Add(time.Duration(n-30) * time.Minute), Service: s, Text: fmt.Sprintf("%s: request %d done in 12 ms", s, n)})
		}
		return privhelper.Response{Log: l}, nil
	}
	return privhelper.Response{App: &v.App}, nil
}
