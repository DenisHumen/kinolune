// SPDX-License-Identifier: MPL-2.0

package server

import (
	"archive/zip"
	"bytes"
	"context"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// filesEnv is the real helper on a socket, over folders of the test, without
// becoming anybody.
func filesEnv(t *testing.T, e *env, people string) (root string) {
	t.Helper()
	root = t.TempDir()
	pools, etc := filepath.Join(root, "pools"), filepath.Join(root, "etc")
	for _, d := range []string{etc, filepath.Join(pools, "tank/shares/docs/.trash") /* only root makes it */, filepath.Join(pools, "tank/shares/secret/.trash")} {
		if err := os.MkdirAll(d, 0o770); err != nil {
			t.Fatal(err)
		}
	}
	for name, text := range map[string]string{
		"passwd": "anna:x:1000:1000::/:/bin/sh\nboris:x:1001:1001::/:/bin/sh\n",
		"group":  "anna:x:1000:\nboris:x:1001:\nwheel:x:10:anna\nalpha-users:x:980:" + people + "\n",
	} {
		if err := os.WriteFile(filepath.Join(etc, name), []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	key := bytes.Repeat([]byte{7}, 32)
	e.ver.ticket = func(user string, uid int) string { return authhelper.NewTicket(key, user, uid, time.Now()) }
	s := samba.Settings{Folders: []samba.Folder{
		{ID: "docs", Name: "Документи", Pool: "tank", Dir: "docs", Everyone: samba.Write, Trash: true},
		{ID: "secret", Name: "Secret", Pool: "tank", Dir: "secret", Everyone: samba.None, People: map[string]string{"anna": samba.Write}},
	}}
	h := files.Helper{
		Key: key, Accounts: auth.GroupFiles{Passwd: []string{filepath.Join(etc, "passwd")}, Group: []string{filepath.Join(etc, "group")}},
		Become: func(int, int, []int) error { return nil }, Log: slog.New(slog.NewTextHandler(io.Discard, nil)),
		Settings: func() (samba.Settings, error) { return s, nil },
		Places:   func(s samba.Settings, user string) []files.Place { return files.PlacesUnder(pools, s, user) },
	}
	sock := filepath.Join(root, "s")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); _ = h.Serve(context.Background(), c) }()
		}
	}()
	e.srv.Files = &files.Client{Socket: sock}
	return pools
}

func (c *client) bytes(method, path string, body io.Reader, hdr ...string) (int, http.Header, string) {
	c.e.t.Helper()
	req, _ := http.NewRequest(method, c.e.ts.URL+path, body)
	req.Header.Set(CSRFHeader, c.csrf)
	for i := 0; i+1 < len(hdr); i += 2 {
		req.Header.Set(hdr[i], hdr[i+1])
	}
	r, err := c.hc.Do(req)
	if err != nil {
		c.e.t.Fatal(err)
	}
	defer r.Body.Close()
	b, _ := io.ReadAll(r.Body)
	return r.StatusCode, r.Header, string(b)
}

func TestFilesInTheBrowser(t *testing.T) {
	e := newEnv(t)
	c := e.admin()
	want(t, c.do("GET", "/api/v1/files", nil), 503, "unavailable")
	root := filesEnv(t, e, "boris")
	c = e.admin() // with a ticket

	r := c.do("GET", "/api/v1/files", nil)
	want(t, r, 200, "")
	if !strings.Contains(r.raw, "Документи") || strings.Contains(r.raw, root) {
		t.Fatalf("places: %s", r.raw)
	}
	want(t, c.do("POST", "/api/v1/files/docs/folder", map[string]any{"path": "", "name": "Нова"}), 201, "")
	want(t, c.do("POST", "/api/v1/files/docs/folder", map[string]any{"path": "", "name": "Нова"}), 409, "exists")
	want(t, c.do("POST", "/api/v1/files/docs/folder", map[string]any{"path": "", "name": "a/b"}), 422, "bad_name")

	// In two parts, as after a lost connection.
	up := "/api/v1/files/docs/upload?size=10&time=1767225600000&path=" + url.QueryEscape("Нова/sub/film.mkv")
	if code, _, body := c.bytes("PUT", up+"&offset=0", strings.NewReader("01234")); code != 200 || !strings.Contains(body, `"done":false,"have":5`) {
		t.Fatal(code, body)
	}
	if code, _, body := c.bytes("PUT", up+"&offset=7", strings.NewReader("789")); code != 409 || !strings.Contains(body, `"have":5`) {
		t.Fatal(code, body)
	}
	r = c.do("GET", up, nil)
	want(t, r, 200, "")
	if r.body["have"] != 5.0 {
		t.Fatal(r.raw)
	}
	if code, _, body := c.bytes("PUT", up+"&offset=5", strings.NewReader("56789")); code != 200 || !strings.Contains(body, `"done":true`) {
		t.Fatal(code, body)
	}
	if code, _, _ := c.bytes("PUT", up+"&offset=5", strings.NewReader("567890")); code != 400 {
		t.Error("more than the file has", code)
	}
	if code, _, _ := c.bytes("PUT", up+"&offset=0", strings.NewReader("x"), CSRFHeader, "no"); code != 403 {
		t.Error("without the token of the page", code)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "tank/shares/docs/Нова/sub/film.mkv")); string(b) != "0123456789" {
		t.Fatalf("%q", b)
	}

	// Whole, a part, and what must never run in this page.
	get := "/api/v1/files/docs/file?path=" + url.QueryEscape("Нова/sub/film.mkv")
	code, h, body := c.bytes("GET", get, nil)
	if code != 200 || body != "0123456789" || h.Get("Content-Type") != "video/x-matroska" || !strings.HasPrefix(h.Get("Content-Security-Policy"), "sandbox") {
		t.Fatal(code, h, body)
	}
	if code, h, body = c.bytes("GET", get, nil, "Range", "bytes=3-5"); code != 206 || body != "345" || h.Get("Content-Range") != "bytes 3-5/10" {
		t.Fatal(code, h, body)
	}
	if code, h, body = c.bytes("GET", get, nil, "Range", "bytes=-2"); code != 206 || body != "89" {
		t.Fatal(code, h, body)
	}
	if err := os.WriteFile(filepath.Join(root, "tank/shares/docs/x.html"), []byte("<script>1</script>"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, h, _ = c.bytes("GET", "/api/v1/files/docs/file?path=x.html", nil); h.Get("Content-Type") != "application/octet-stream" || !strings.HasPrefix(h.Get("Content-Disposition"), "attachment") || h.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatal(h)
	}
	for _, p := range []string{"../secret/x", "/etc/passwd", "..%2f..", "no-such"} {
		if code, _, body := c.bytes("GET", "/api/v1/files/docs/file?path="+p, nil); code != 404 {
			t.Errorf("%s: %d %s", p, code, body)
		}
	}
	code, h, body = c.bytes("GET", "/api/v1/files/docs/zip?path=&name="+url.QueryEscape("Нова")+"&name=x.html", nil)
	if z, err := zip.NewReader(strings.NewReader(body), int64(len(body))); code != 200 || err != nil || len(z.File) != 4 || h.Get("Content-Type") != "application/zip" {
		t.Fatal(code, h, err)
	}

	// Many at once; what did not work is named.
	r = c.do("POST", "/api/v1/files/docs/do/delete", map[string]any{"paths": []string{"x.html", "no-such"}})
	want(t, r, 200, "")
	if f, _ := r.body["failed"].([]any); len(f) != 1 || !strings.Contains(r.raw, `"path":"no-such","error":"not_found"`) {
		t.Fatal(r.raw)
	}
	r = c.do("GET", "/api/v1/files/docs/list?path=&trash=1", nil)
	if !strings.Contains(r.raw, "x.html") {
		t.Fatal(r.raw)
	}
	want(t, c.do("POST", "/api/v1/files/docs/do/restore", map[string]any{"paths": []string{"x.html"}}), 200, "")
	r = c.do("POST", "/api/v1/files/docs/do/move", map[string]any{"paths": []string{"x.html"}, "to": "secret", "dir": ""})
	want(t, r, 200, "")
	if _, err := os.Stat(filepath.Join(root, "tank/shares/secret/x.html")); err != nil {
		t.Fatal(err, r.raw)
	}
	want(t, c.do("POST", "/api/v1/files/docs/do/explode", map[string]any{"paths": []string{"x"}}), 404, "not_found")
	want(t, c.do("POST", "/api/v1/files/docs/do/delete", map[string]any{}), 400, "bad_request")
	if r = c.do("GET", "/api/v1/file-tasks", nil); !strings.Contains(r.raw, `"tasks":[]`) {
		t.Errorf("a work that was told stays: %s", r.raw)
	}
}

// Somebody of the family gets files and nothing of the system.
func TestFilesOfAnOrdinaryPerson(t *testing.T) {
	e := newEnv(t)
	root := filesEnv(t, e, "boris")
	if err := os.WriteFile(filepath.Join(root, "tank/shares/secret/x"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	c := e.client()
	want(t, c.login("boris", "battery staple"), 403, "not_admin") // as before, unless asked for files
	r := c.do("POST", "/api/v1/session", map[string]any{"username": "boris", "password": "battery staple", "files": true})
	want(t, r, 200, "")
	if r.body["role"] != "user" {
		t.Fatal(r.raw)
	}
	c.csrf, _ = r.body["csrf_token"].(string)
	want(t, c.do("GET", "/api/v1/session", nil), 200, "")
	r = c.do("GET", "/api/v1/files", nil)
	want(t, r, 200, "")
	if strings.Contains(r.raw, "Secret") {
		t.Fatal("a folder that is not for them: ", r.raw)
	}
	want(t, c.do("GET", "/api/v1/files/secret/list", nil), 404, "not_found")
	want(t, c.do("POST", "/api/v1/files/docs/do/move", map[string]any{"paths": []string{"x"}, "to": "secret"}), 200, "")
	for _, p := range []string{"/api/v1/system", "/api/v1/users", "/api/v1/storage", "/api/v1/services", "/api/v1/snapshots"} {
		want(t, c.do("GET", p, nil), 403, "")
	}
	want(t, c.do("DELETE", "/api/v1/session", nil), 204, "")
	want(t, c.do("GET", "/api/v1/files", nil), 401, "unauthorized")
}

// Taken out of the family since the log-in: nothing opens.
func TestFilesAskWhoIsInTheFamilyNow(t *testing.T) {
	e := newEnv(t)
	filesEnv(t, e, "")
	c := e.client()
	want(t, c.do("POST", "/api/v1/session", map[string]any{"username": "boris", "password": "battery staple", "files": true}), 200, "")
	want(t, c.do("GET", "/api/v1/files", nil), 401, "unauthorized")
	// The owner is as the installer makes them: in wheel only (BUG-749).
	want(t, e.admin().do("GET", "/api/v1/files", nil), 200, "")
}

func TestFilesAreInTheDescription(t *testing.T) {
	for _, p := range []string{"", "/{place}/list", "/{place}/file", "/{place}/zip", "/{place}/versions", "/{place}/folder", "/{place}/upload", "/{place}/do/{action}"} {
		if !strings.Contains(string(openAPI), "\n  /api/v1/files"+p+":\n") {
			t.Errorf("openapi.yaml lacks %s", p)
		}
	}
}
