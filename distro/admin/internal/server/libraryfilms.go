// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"errors"
	"net/http"
	"path"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/i18n"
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
	resp, ok := s.ask(w, r, sess, s.Storage, s.filmsFolder(req.Name), false)
	if !ok {
		return
	}
	if resp.LibraryMove == nil {
		writeError(w, http.StatusBadGateway, "media_failed", "no folder")
		return
	}
	at = resp.LibraryMove.To
	if err := s.addFilms(r.Context(), sess.User, req.Name, at, req.Language); err != nil {
		s.mediaFailed(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"path": at, "made": true})
}

// filmsFolder asks the helper for the folder of the films on their storage.
func (s *Server) filmsFolder(name string) privhelper.Request {
	return privhelper.Request{Op: privhelper.OpFilmsFolder, Library: &privhelper.LibraryMove{Title: name, Pool: s.filmsStorage()}}
}

// addFilms makes the first library, of the folder at (below Media).
func (s *Server) addFilms(ctx context.Context, user, name, at, language string) error {
	// The films of a new server are described in the language of who sets it
	// up (BUG-771). An older media server has no such setting.
	if l := filmLanguages[language]; l != "" {
		if err := s.Media.Do(ctx, user, http.MethodPut, "system/language", map[string]string{"language": l}, nil); err != nil {
			s.log().Warn("language of descriptions", "err", err)
		}
	}
	return s.Media.Do(ctx, user, http.MethodPost, "libraries",
		map[string]string{"name": name, "path": path.Join(samba.MediaDir, at), "content": "video"}, nil)
}

// filmsWait is how long the first library waits for a storage of the empty
// disks beside the system disk (BUG-856). Whoever never makes one still gets
// a folder of films.
const filmsWait = 15 * time.Minute

// FirstFilms makes the first library of a server whose storage came with the
// installation (BUG-850), once in its life: whoever signs in on a phone before
// ever opening these pages would otherwise be asked for a folder of films on
// a server that has none. It ends when that is settled, or with ctx.
func (s *Server) FirstFilms(ctx context.Context, language string) {
	// The phone may be at the door in the first minute, and the media server
	// needs a part of it to start: two seconds for that long, rarer afterwards.
	wait, start := 2*time.Second, time.Now()
	for try := 0; ; try++ {
		if try > 30 {
			wait = min(2*wait, 5*time.Minute)
		}
		once, cancel := context.WithTimeout(ctx, 30*time.Second)
		settled, err := s.firstFilms(once, language, time.Since(start) < filmsWait)
		cancel()
		if settled {
			return
		}
		if err != nil {
			s.log().Debug("first library", "err", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
	}
}

// firstFilms: true when there is nothing left to do, now and later. patient:
// empty disks may still become a storage.
func (s *Server) firstFilms(ctx context.Context, language string, patient bool) (bool, error) {
	if s.Media == nil || s.Accounts == nil || s.Storage == nil {
		return true, nil
	}
	s.stepsMu.Lock()
	known := s.loadSteps().Library
	s.stepsMu.Unlock()
	if known {
		return true, nil
	}
	if s.filmsStorage() == "" {
		return false, nil // Comes with the first storage, or from the pages.
	}
	if patient && s.emptyDisksWait(ctx) {
		return false, nil
	}
	people, err := s.Accounts.Do(ctx, privhelper.Request{Op: privhelper.OpUsers})
	if err != nil {
		return false, err
	}
	i := slices.IndexFunc(people.Users, func(u privhelper.User) bool { return u.Admin })
	if i < 0 {
		return false, nil
	}
	s.filmsMu.Lock()
	defer s.filmsMu.Unlock()
	all, err := s.mediaLibraries(ctx, people.Users[i].Name)
	if err != nil {
		return false, err
	}
	if len(all) == 0 {
		words, ok := i18n.Load(language)
		if !ok {
			words, _ = i18n.Load("en")
		}
		name := words.T("library.films_folder")
		resp, err := s.Storage.Do(ctx, s.filmsFolder(name))
		if err == nil && resp.LibraryMove == nil {
			err = errors.New("no folder")
		}
		if err == nil {
			err = s.addFilms(ctx, people.Users[i].Name, name, resp.LibraryMove.To, language)
		}
		if err != nil {
			return false, err
		}
		s.log().Info("first library made", "path", resp.LibraryMove.To)
	}
	// A library that is removed later stays away. The note goes to the disk at once,
	// the library and its folder only after a while: with the power cut in between, a
	// new server stayed without a place for films (BUG-973).
	syncDisks()
	s.stepsMu.Lock()
	defer s.stepsMu.Unlock()
	f := s.loadSteps()
	f.Library = true
	err = s.saveSteps(f)
	return err == nil, err
}

// syncDisks writes out what all programs have written so far (tests replace it).
var syncDisks = syscall.Sync

// filmLanguages: of the pages, as the media server takes them.
var filmLanguages = map[string]string{"ru": "ru-RU", "en": "en-US", "uk": "uk-UA"}

func (s *Server) mediaLibraries(ctx context.Context, user string) ([]mediaLibrary, error) {
	var all struct {
		Libraries []mediaLibrary `json:"libraries"`
	}
	err := s.askMedia(ctx, user, "libraries/status", &all)
	return all.Libraries, err
}

// filmLibrary is the folder of the first library of films in Media, "" without one.
func (s *Server) filmLibrary(ctx context.Context, user string) (string, error) {
	all, err := s.mediaLibraries(ctx, user)
	for _, l := range all {
		if at, ok := strings.CutPrefix(l.Path, samba.MediaDir+"/"); ok && (l.Content == "" || l.Content == "video") {
			return at, nil
		}
	}
	return "", err
}

// filmsStorage is where the first films go: a media archive is made for them,
// then a pool, one of disks of its own before the rest of the system disk
// (BUG-856); "" is the system disk.
func (s *Server) filmsStorage() string {
	for _, a := range s.knownArchives() {
		return a.Name
	}
	pools := s.poolList()
	for _, p := range pools {
		if !p.System {
			return p.Name
		}
	}
	for _, p := range pools {
		return p.Name
	}
	return ""
}

// emptyDisksWait: the only storage is the rest of the system disk, and an
// empty disk beside it waits to be one.
func (s *Server) emptyDisksWait(ctx context.Context) bool {
	pools := s.poolList()
	if len(s.knownArchives()) > 0 || slices.ContainsFunc(pools, func(p storage.Pool) bool { return !p.System }) {
		return false
	}
	rep, err := s.listDisks(ctx)
	if err != nil {
		s.log().Debug("disks for the first library", "err", err)
		return false
	}
	return slices.ContainsFunc(candidates(rep, nil), func(c StorageCandidate) bool { return !c.HasData })
}

func (s *Server) mediaFailed(w http.ResponseWriter, err error) {
	s.log().Error("media server", "err", err)
	if s.Media == nil || errors.Is(err, mediaproxy.ErrDown) {
		writeError(w, http.StatusServiceUnavailable, "media_unavailable", "the media server does not answer")
		return
	}
	writeError(w, http.StatusBadGateway, "media_failed", "the media server failed")
}
