// SPDX-License-Identifier: MPL-2.0

package server

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/desktop"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
)

func TestHomeFolders(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	dir, err := os.MkdirTemp("", "door")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	ln, err := net.Listen("unix", dir+"/s")
	if err != nil {
		t.Fatal(err)
	}
	libs := map[int]map[string]any{7: {"id": 7, "path": "/var/srv/media/Music", "content": "music"}}
	next := 8
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			list := []any{}
			for _, l := range libs {
				list = append(list, l)
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"libraries": list})
		case http.MethodPost:
			x := map[string]any{"id": next}
			_ = json.NewDecoder(r.Body).Decode(&x)
			libs[next] = x
			next++
			w.WriteHeader(http.StatusCreated)
		case http.MethodDelete:
			var id int
			_ = json.Unmarshal([]byte(strings.TrimPrefix(r.URL.Path, "/api/v1/libraries/")), &id)
			delete(libs, id)
			w.WriteHeader(http.StatusNoContent)
		}
	})}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { srv.Close() })

	settings, done := dir+"/settings.json", dir+"/done.json"
	choose := func(body string) {
		t.Helper()
		if err := os.WriteFile(settings, []byte(`{"folders":[`+body+`]}`), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	sync := func(libraries int, why string) {
		t.Helper()
		if err := e.srv.homeFolders(t.Context(), settings, done); err != nil || len(libs) != libraries {
			t.Errorf("%s: %v %v", why, err, libs)
		}
	}
	sync(1, "never turned on")
	choose(`{"name":"Видео","content":"video"}`)
	if err := e.srv.homeFolders(t.Context(), settings, done); err == nil {
		t.Error("settled without a media server")
	}
	e.srv.Media = mediaproxy.New(dir + "/s")
	sync(2, "a new folder")
	if l := libs[8]; l["path"] != "/var/srv/media/Видео" || l["name"] != "Видео" || l["content"] != "video" {
		t.Error(l)
	}
	sync(2, "again")
	delete(libs, 8)
	sync(1, "removed on the pages")
	choose(`{"name":"Music","content":"music"}`)
	sync(1, "is a library already")
	choose(``)
	sync(0, "the folder was taken away")
	choose(`{"name":"Видео","content":"video"}`)
	sync(1, "chosen once more")
}

func TestLocalPages(t *testing.T) {
	e := newEnv(t)
	e.srv.Info.Edition = desktop.Edition
	h := e.srv.Local(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusMovedPermanently) }))
	ask := func(from, host, origin, path, body string) int {
		method := "GET"
		if body != "" {
			method = "POST"
		}
		r := httptest.NewRequest(method, "http://"+host+path, strings.NewReader(body))
		r.RemoteAddr = from
		if body != "" {
			r.Header.Set("Content-Type", "application/json")
		}
		if origin != "" {
			r.Header.Set("Origin", origin)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w.Code
	}
	login := `{"username":"anna","password":"correct horse"}`
	for _, x := range []struct {
		from, host, origin, path, body string
		want                           int
	}{
		{"127.0.0.1:5000", "localhost", "", "/", "", 200},
		{"[::1]:5000", "localhost", "", "/api/v1/info", "", 200},
		{"127.0.0.1:5000", "localhost", "http://localhost", "/api/v1/session", login, 200},
		{"127.0.0.1:5000", "localhost", "https://localhost", "/api/v1/session", login, 403},
		{"127.0.0.1:5000", "localhost", "http://evil.example", "/api/v1/session", login, 403},
		{"127.0.0.1:5000", "evil.example", "", "/", "", 301}, // DNS rebinding
		{"192.168.1.20:5000", "localhost", "", "/", "", 301},
		{"192.168.1.20:5000", "192.168.1.5", "http://192.168.1.5", "/api/v1/session", login, 301},
	} {
		if got := ask(x.from, x.host, x.origin, x.path, x.body); got != x.want {
			t.Errorf("%+v: %d", x, got)
		}
	}
	// Nobody else is trusted over http.
	c := e.client()
	want(t, c.do("POST", "/api/v1/session", map[string]string{"username": "anna", "password": "correct horse"}, "Origin", "http://localhost"), 403, "csrf")
}

func TestNoResetOnDesktop(t *testing.T) {
	e := newEnv(t)
	withAccounts(e)
	e.srv.Info.Edition = desktop.Edition
	want(t, e.admin().do("POST", "/api/v1/reset", map[string]string{"name": "kinolune", "admin_password": "correct horse"}), 404, "not_found")
}
