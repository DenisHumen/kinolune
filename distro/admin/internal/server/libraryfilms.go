// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"errors"
	"net/http"
	"path"
	"strings"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// filmsPlace is POST /api/v1/library-films: where films go to. A fresh system
// has no library, and a film copied to Media would never be seen: the first
// library is made here, on a storage.
func (s *Server) filmsPlace(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Name     string `json:"name"`
		Language string `json:"language"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	// Two windows at once make one library.
	s.filmsMu.Lock()
	defer s.filmsMu.Unlock()
	at, err := s.filmLibrary(r.Context(), sess.User)
	if err != nil {
		s.mediaFailed(w, err)
		return
	}
	if at != "" {
		writeJSON(w, http.StatusOK, map[string]any{"path": at, "made": false})
		return
	}
	resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpFilmsFolder,
		Library: &privhelper.LibraryMove{Title: req.Name, Pool: s.filmsStorage()}}, false)
	if !ok {
		return
	}
	if resp.LibraryMove == nil {
		writeError(w, http.StatusBadGateway, "media_failed", "no folder")
		return
	}
	at = resp.LibraryMove.To
	// The films of a new server are described in the language of who sets it
	// up (BUG-771). An older media server has no such setting.
	if l := filmLanguages[req.Language]; l != "" {
		if err := s.Media.Do(r.Context(), sess.User, http.MethodPut, "system/language", map[string]string{"language": l}, nil); err != nil {
			s.log().Warn("language of descriptions", "err", err)
		}
	}
	if err := s.Media.Do(r.Context(), sess.User, http.MethodPost, "libraries",
		map[string]string{"name": req.Name, "path": path.Join(samba.MediaDir, at), "content": "video"}, nil); err != nil {
		s.mediaFailed(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"path": at, "made": true})
}

// filmLanguages: of the pages, as the media server takes them.
var filmLanguages = map[string]string{"ru": "ru-RU", "en": "en-US", "uk": "uk-UA"}

// filmLibrary is the folder of the first library of films in Media, "" without one.
func (s *Server) filmLibrary(ctx context.Context, user string) (string, error) {
	var all struct {
		Libraries []struct {
			Path    string `json:"path"`
			Content string `json:"content"`
		} `json:"libraries"`
	}
	if err := s.askMedia(ctx, user, "libraries/status", &all); err != nil {
		return "", err
	}
	for _, l := range all.Libraries {
		if at, ok := strings.CutPrefix(l.Path, samba.MediaDir+"/"); ok && (l.Content == "" || l.Content == "video") {
			return at, nil
		}
	}
	return "", nil
}

// filmsStorage is where the first films go: a media archive is made for them,
// then a pool; "" is the system disk.
func (s *Server) filmsStorage() string {
	for _, a := range s.knownArchives() {
		return a.Name
	}
	for _, p := range s.poolList() {
		return p.Name
	}
	return ""
}

func (s *Server) mediaFailed(w http.ResponseWriter, err error) {
	s.log().Error("media server", "err", err)
	if s.Media == nil || errors.Is(err, mediaproxy.ErrDown) {
		writeError(w, http.StatusServiceUnavailable, "media_unavailable", "the media server does not answer")
		return
	}
	writeError(w, http.StatusBadGateway, "media_failed", "the media server failed")
}
