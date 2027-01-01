// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

type filmsHelper struct{ asked []privhelper.Request }

func (f *filmsHelper) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	f.asked = append(f.asked, req)
	return privhelper.Response{OK: true, LibraryMove: &privhelper.LibraryMove{To: strings.TrimPrefix(req.Library.Pool+"/"+req.Library.Title, "/")}}, nil
}

func TestFilmsPlace(t *testing.T) {
	e := newEnv(t)
	dir, err := os.MkdirTemp("", "door")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	ln, err := net.Listen("unix", dir+"/s")
	if err != nil {
		t.Fatal(err)
	}
	// Music is no place for films.
	list := []map[string]any{{"path": "/var/srv/media/tank/Music", "content": "music"}}
	language := ""
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_ = json.NewEncoder(w).Encode(map[string]any{"libraries": list})
			return
		}
		b, _ := io.ReadAll(r.Body)
		if r.Method == http.MethodPut && r.URL.Path == "/api/v1/system/language" {
			language = string(b)
			return
		}
		var x map[string]any
		if r.URL.Path != "/api/v1/libraries" || json.Unmarshal(b, &x) != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		list = append(list, x)
		w.WriteHeader(http.StatusCreated)
	})}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { srv.Close() })
	f := &filmsHelper{}
	e.srv.Storage = f
	var pools []storage.Pool
	var archives []archive.Archive
	e.srv.pools, e.srv.archives = func() []storage.Pool { return pools }, func() []archive.Archive { return archives }
	c := e.admin()
	ask := func() resp {
		return c.do("POST", "/api/v1/library-films", map[string]string{"name": "Films", "language": "uk"})
	}
	want(t, ask(), 503, "media_unavailable")
	e.srv.Media = mediaproxy.New(dir + "/s")

	pools = []storage.Pool{{Name: "tank"}}
	for i, made := range []bool{true, false} {
		r := ask()
		want(t, r, 200, "")
		if r.body["path"] != "tank/Films" || r.body["made"] != made || len(f.asked) != 1 || len(list) != 2 {
			t.Errorf("%d: %s %+v %v", i, r.raw, f.asked, list)
		}
	}
	if language != `{"language":"uk-UA"}` {
		t.Error("described in", language)
	}
	if got := list[1]; got["path"] != "/var/srv/media/tank/Films" || got["content"] != "video" || got["name"] != "Films" {
		t.Errorf("%v", got)
	}
	for _, x := range []struct {
		archives []archive.Archive
		pools    []storage.Pool
		path     string
	}{{[]archive.Archive{{Name: "cinema"}}, pools, "cinema/Films"}, {nil, nil, "Films"}} {
		list, archives, pools = nil, x.archives, x.pools
		if r := ask(); r.body["path"] != x.path {
			t.Errorf("%s, not %s", r.raw, x.path)
		}
	}
	want(t, e.client().do("POST", "/api/v1/library-films", map[string]string{"name": "Films"}), 401, "unauthorized")
}
