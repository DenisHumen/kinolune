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
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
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

	// A phone signs in before anybody opens the pages (BUG-850).
	withAccounts(e)
	media := e.srv.Media
	e.srv.FirstSteps = t.TempDir() + "/steps.json"
	patient := true
	first := func(settled bool, libraries int, why string) {
		t.Helper()
		if got, err := e.srv.firstFilms(t.Context(), "uk", patient); got != settled || len(list) != libraries {
			t.Errorf("%s: %v %v %v", why, got, err, list)
		}
	}
	list, archives, pools, language = nil, nil, nil, ""
	first(false, 0, "no storage yet")
	pools = []storage.Pool{{Name: "media"}}
	e.srv.Media = mediaproxy.New(dir + "/none")
	first(false, 0, "the media server is not up yet")
	e.srv.Media = media
	// The note that it is made is written only when the library is on the disk (BUG-973).
	synced := false
	defer func(f func()) { syncDisks = f }(syncDisks)
	syncDisks = func() { synced = len(list) == 1 && !e.srv.loadSteps().Library }
	first(true, 1, "a fresh system")
	if !synced || !e.srv.loadSteps().Library {
		t.Error("the library could be lost in a power cut, and not made again")
	}
	if list[0]["path"] != "/var/srv/media/media/Фільми" || list[0]["name"] != "Фільми" || language != `{"language":"uk-UA"}` {
		t.Errorf("%v %s", list, language)
	}
	list = nil
	first(true, 0, "removed by its owner")
	e.srv.FirstSteps = t.TempDir() + "/steps.json"
	list = []map[string]any{{"path": "/var/srv/media/tank/Music", "content": "music"}}
	first(true, 1, "set up already")

	// Empty disks beside the system disk: their storage comes first (BUG-856).
	empty := system.Drive{ID: "big", Size: 4e12, Devices: []string{"/dev/sda"}, Blocks: []system.Block{{Device: "/dev/sda"}}}
	full := system.Drive{ID: "old", Size: 4e12, Devices: []string{"/dev/sdb"}, Blocks: []system.Block{{Device: "/dev/sdb", FSType: "ntfs"}}}
	stick := system.Drive{ID: "stick", Size: 64e9, Removable: true, Devices: []string{"/dev/sdc"}, Blocks: []system.Block{{Device: "/dev/sdc"}}}
	fresh := func(drives ...system.Drive) {
		e.srv.FirstSteps, list = t.TempDir()+"/steps.json", nil
		e.srv.Disks = &filmDisks{Disks: e.srv.Disks, drives: drives}
	}
	home, big := storage.Pool{Name: "home", System: true}, storage.Pool{Name: "media"}
	path := func(want string) {
		t.Helper()
		if len(list) != 1 || list[0]["path"] != want {
			t.Errorf("%v, not %s", list, want)
		}
	}
	pools = []storage.Pool{home}
	fresh(full, stick)
	first(true, 1, "nothing to wait for")
	path("/var/srv/media/home/Фільми")
	fresh(empty)
	first(false, 0, "an empty disk waits")
	pools = []storage.Pool{home, big}
	first(true, 1, "it is a storage now")
	path("/var/srv/media/media/Фільми")
	pools = []storage.Pool{home}
	fresh(empty)
	patient = false
	first(true, 1, "nobody made one")
	path("/var/srv/media/home/Фільми")
}

// filmDisks has the drives it is told.
type filmDisks struct {
	Disks
	drives []system.Drive
}

func (d *filmDisks) List(context.Context) (system.DiskReport, error) {
	return system.DiskReport{Drives: d.drives}, nil
}
