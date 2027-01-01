// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"errors"
	"net/http"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// A library goes to another pool (DIST-048): the storage helper copies the
// files, this daemon tells the media server the new folder, the helper erases
// the old files. The media server keeps the rows of the films, so nothing is
// recognised again and no place in a film is lost.

// libraryEvery is how often a move is looked at while there is one.
const libraryEvery = 5 * time.Second

// mediaLibrary is what of LibraryInfo matters here.
type mediaLibrary struct {
	ID      int64  `json:"id"`
	Name    string `json:"name"`
	Path    string `json:"path"`
	Managed string `json:"managed"`
}

func within(dir, p string) bool { return p == dir || strings.HasPrefix(p, dir+"/") }

func (s *Server) libraryMove(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.libraryDo(w, r, sess, privhelper.Request{Op: privhelper.OpLibraryMove}, http.StatusOK)
}

func (s *Server) libraryDo(w http.ResponseWriter, r *http.Request, sess *auth.Session, req privhelper.Request, status int) {
	if resp, ok := s.ask(w, r, sess, s.Storage, req, false); ok {
		writeJSON(w, status, map[string]any{"move": resp.LibraryMove})
	}
}

func (s *Server) startLibraryMove(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Library int64  `json:"library"`
		Pool    string `json:"pool"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if s.Media == nil {
		writeError(w, http.StatusServiceUnavailable, "media_unavailable", "the media server is not installed")
		return
	}
	var all struct {
		Libraries []mediaLibrary `json:"libraries"`
	}
	if err := s.Media.Do(r.Context(), sess.User, http.MethodGet, "libraries/status", nil, &all); err != nil {
		s.log().Error("media server", "err", err)
		if errors.Is(err, mediaproxy.ErrDown) {
			writeError(w, http.StatusServiceUnavailable, "media_unavailable", "the media server does not answer")
		} else {
			writeError(w, http.StatusBadGateway, "media_failed", "the media server failed")
		}
		return
	}
	var lib *mediaLibrary
	for i, l := range all.Libraries {
		if l.ID == req.Library {
			lib = &all.Libraries[i]
		}
	}
	if lib == nil {
		writeError(w, http.StatusNotFound, "not_found", "no such library")
		return
	}
	from, ok := strings.CutPrefix(lib.Path, samba.MediaDir+"/")
	if !ok || lib.Managed == "config" {
		// The whole share, a folder elsewhere, or named in a file.
		writeError(w, http.StatusConflict, "conflict", "library_fixed")
		return
	}
	// The media server takes no library inside another one.
	for _, l := range all.Libraries {
		if l.ID != lib.ID && l.Path != "" && within(l.Path, path.Join(samba.MediaDir, req.Pool)) {
			writeError(w, http.StatusConflict, "conflict", "library_there")
			return
		}
	}
	s.libraryDo(w, r, sess, privhelper.Request{Op: privhelper.OpLibraryMoveStart, Library: &privhelper.LibraryMove{
		Library: lib.ID, Title: lib.Name, By: sess.User, From: from, Pool: req.Pool}}, http.StatusAccepted)
	s.wakeLibraryMove()
}

// stopLibraryMove gives up a move, or puts the result of the last one away.
func (s *Server) stopLibraryMove(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpLibraryMove}, false)
	if !ok {
		return
	}
	if resp.LibraryMove == nil {
		writeJSON(w, http.StatusOK, map[string]any{"move": nil})
		return
	}
	s.libraryDo(w, r, sess, privhelper.Request{Op: privhelper.OpLibraryMoveStop,
		Library: &privhelper.LibraryMove{ID: resp.LibraryMove.ID}}, http.StatusOK)
}

func (s *Server) libraryWake() chan struct{} {
	s.wakeOnce.Do(func() { s.wake = make(chan struct{}, 1) })
	return s.wake
}

func (s *Server) wakeLibraryMove() {
	select {
	case s.libraryWake() <- struct{}{}:
	default:
	}
}

// KeepLibraryMove switches the media server over when the files of a library
// are in their new place, until ctx ends.
func (s *Server) KeepLibraryMove(ctx context.Context) {
	if s.Media == nil || s.Storage == nil {
		return
	}
	for {
		var next <-chan time.Time
		if s.switchLibrary(ctx) {
			next = time.After(libraryEvery)
		}
		select {
		case <-ctx.Done():
			return
		case <-s.libraryWake():
		case <-next:
		}
	}
}

// switchLibrary does it once; more says whether to look again soon.
func (s *Server) switchLibrary(ctx context.Context) (more bool) {
	ctx, cancel := context.WithTimeout(ctx, time.Minute)
	defer cancel()
	resp, err := s.Storage.Do(ctx, privhelper.Request{Op: privhelper.OpLibraryMove})
	if err != nil {
		s.log().Warn("library move", "err", err)
		return true
	}
	m := resp.LibraryMove
	if m == nil || (m.Phase != privhelper.PhaseCopying && m.Phase != privhelper.PhaseCopied) {
		return false
	}
	if m.Phase == privhelper.PhaseCopying {
		return true
	}
	done := privhelper.Request{Op: privhelper.OpLibraryMoveSwitched, Library: &privhelper.LibraryMove{ID: m.ID}}
	err = s.Media.Do(ctx, s.libraryActor(ctx, m.By), http.MethodPatch, "libraries/"+strconv.FormatInt(m.Library, 10),
		map[string]string{"path": path.Join(samba.MediaDir, m.To)}, nil)
	var refused *mediaproxy.Error
	if errors.As(err, &refused) && refused.Status >= 400 && refused.Status < 500 && refused.Status != http.StatusUnauthorized {
		// The library is gone, or another one took the place meanwhile.
		s.log().Error("the media server refuses the new folder of a library", "library", m.Library, "err", err)
		done.Op, done.Library.Error = privhelper.OpLibraryMoveStop, "refused"
	} else if err != nil {
		s.log().Warn("the media server does not know the new folder of a library yet", "library", m.Library, "err", err)
		return true
	}
	if _, err := s.Storage.Do(ctx, done); err != nil {
		s.log().Warn("library move", "err", err)
		return true
	}
	return false
}

// libraryActor is who asked, or another administrator if they are gone.
func (s *Server) libraryActor(ctx context.Context, by string) string {
	if s.Accounts == nil {
		return by
	}
	resp, err := s.Accounts.Do(ctx, privhelper.Request{Op: privhelper.OpUsers})
	if err != nil {
		return by
	}
	other := by
	for _, u := range resp.Users {
		if u.Admin && u.Name == by {
			return by
		}
		if u.Admin {
			other = u.Name
		}
	}
	return other
}
