// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// fakeMover is the storage helper: the copying is done at the second look.
type fakeMover struct {
	mu    sync.Mutex
	move  *privhelper.LibraryMove
	looks int
	ops   []string
}

func (f *fakeMover) Do(_ context.Context, req privhelper.Request) (privhelper.Response, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ops = append(f.ops, req.Op)
	switch req.Op {
	case privhelper.OpLibraryMoveStart:
		m := *req.Library
		m.ID, m.Phase = "abc", privhelper.PhaseCopying
		f.move = &m
	case privhelper.OpLibraryMoveSwitched:
		f.move.Phase = privhelper.PhaseDone
	case privhelper.OpLibraryMoveStop:
		f.move.Phase, f.move.Error = privhelper.PhaseFailed, req.Library.Error
		if req.Library.Error == "" {
			f.move = nil
		}
	default:
		if f.looks++; f.looks > 1 && f.move != nil && f.move.Phase == privhelper.PhaseCopying {
			f.move.Phase, f.move.To = privhelper.PhaseCopied, "new/Films"
		}
	}
	resp := privhelper.Response{OK: true}
	if f.move != nil {
		m := *f.move
		resp.LibraryMove = &m
	}
	return resp, nil
}

// libraries is a media server with some libraries.
type libraries struct {
	mu     sync.Mutex
	status int
	seen   []string
}

func (l *libraries) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		_ = json.NewEncoder(w).Encode(map[string]any{"libraries": []map[string]any{
			{"id": 1, "name": "Films", "path": "/var/srv/media/tank/Films", "managed": "api"},
			{"id": 2, "name": "All", "path": "/var/srv/media/full", "managed": "api"},
			{"id": 3, "name": "File", "path": "/var/srv/media/tank/File", "managed": "config"},
			{"id": 5, "name": "Else", "path": "/var/srv/mediaelse/x", "managed": "api"},
		}})
		return
	}
	body, _ := io.ReadAll(r.Body)
	l.mu.Lock()
	defer l.mu.Unlock()
	l.seen = append(l.seen, strings.Join([]string{r.Method, r.URL.Path, r.Header.Get(mediaproxy.UserHeader), string(body)}, " "))
	w.WriteHeader(l.status)
}

func libraryEnv(t *testing.T, status int) (*env, *libraries, *fakeMover) {
	t.Helper()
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
	l, f := &libraries{status: status}, &fakeMover{}
	srv := &http.Server{Handler: l}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { srv.Close() })
	e.srv.Media, e.srv.Storage = mediaproxy.New(dir+"/s"), f
	// Anna asked and is no administrator any more by the time of the switch.
	e.srv.Accounts = &fakeAccounts{users: []privhelper.User{{Name: "anna"}, {Name: "olena", Admin: true}}}
	return e, l, f
}

func TestLibraryMoveRules(t *testing.T) {
	e, _, f := libraryEnv(t, 200)
	c := e.admin()
	for _, x := range []struct {
		library int
		pool    string
		status  int
		message string
	}{
		{9, "new", 404, ""}, {3, "new", 409, "library_fixed"},
		{5, "new", 409, "library_fixed"}, {1, "full", 409, "library_there"},
	} {
		r := c.do("POST", "/api/v1/library-move", map[string]any{"library": x.library, "pool": x.pool})
		if r.code != x.status || !strings.Contains(r.raw, x.message) {
			t.Errorf("%+v: %d %s", x, r.code, r.raw)
		}
	}
	if len(f.ops) != 0 {
		t.Fatal(f.ops)
	}
	want(t, e.client().do("POST", "/api/v1/library-move", map[string]any{"library": 1, "pool": "new"}), 401, "unauthorized")
}

func TestLibraryMoveSwitches(t *testing.T) {
	for _, x := range []struct {
		status int
		phase  string
		why    string
	}{{200, privhelper.PhaseDone, ""}, {409, privhelper.PhaseFailed, "refused"}} {
		e, l, f := libraryEnv(t, x.status)
		c := e.admin()
		r := c.do("POST", "/api/v1/library-move", map[string]any{"library": 1, "pool": "new"})
		want(t, r, 202, "")
		if f.move.From != "tank/Films" || f.move.By != "anna" || f.move.Title != "Films" {
			t.Fatalf("%+v", f.move)
		}
		if !e.srv.switchLibrary(t.Context()) {
			t.Fatal("stopped looking while the files are copied")
		}
		if e.srv.switchLibrary(t.Context()) {
			t.Fatal("does not end")
		}
		if len(l.seen) != 1 || l.seen[0] != `PATCH /api/v1/libraries/1 olena {"path":"/var/srv/media/new/Films"}` {
			t.Fatalf("%q", l.seen)
		}
		if f.move.Phase != x.phase || f.move.Error != x.why {
			t.Fatalf("%+v", f.move)
		}
		want(t, c.do("DELETE", "/api/v1/library-move", nil), 200, "")
		if r := c.do("GET", "/api/v1/library-move", nil); r.raw != `{"move":null}` && strings.TrimSpace(r.raw) != `{"move":null}` {
			t.Fatal(r.raw)
		}
	}
}

// The media server is being updated: the old files wait.
func TestLibraryMoveWaitsForTheServer(t *testing.T) {
	e, _, f := libraryEnv(t, 503)
	f.move, f.looks = &privhelper.LibraryMove{ID: "abc", Library: 1, By: "anna", Phase: privhelper.PhaseCopied, To: "new/Films"}, 5
	if !e.srv.switchLibrary(t.Context()) || f.move.Phase != privhelper.PhaseCopied {
		t.Fatalf("%+v", f.move)
	}
	e.srv.Media = mediaproxy.New("/nonexistent/door.sock")
	if !e.srv.switchLibrary(t.Context()) || f.move.Phase != privhelper.PhaseCopied {
		t.Fatalf("%+v", f.move)
	}
	// And a start of this service finds the move by itself.
	e2, _, f2 := libraryEnv(t, 200)
	f2.move, f2.looks = &privhelper.LibraryMove{ID: "abc", Library: 1, Phase: privhelper.PhaseCopied, To: "new/Films"}, 5
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	go e2.srv.KeepLibraryMove(ctx)
	for range 200 {
		f2.mu.Lock()
		ok := slices.Contains(f2.ops, privhelper.OpLibraryMoveSwitched)
		f2.mu.Unlock()
		if ok {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("not switched")
}
