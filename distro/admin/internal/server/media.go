// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/mediaproxy"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// mediaPrefix is where the media server appears under this address.
const mediaPrefix = "/api/v1/media/"

// peopleEvery is how often the media server hears who the people of the
// system are, changed here or not: a user may be deleted in the console.
const peopleEvery = 5 * time.Minute

// media forwards to the media server as the administrator signed in here.
func (s *Server) media(w http.ResponseWriter, r *http.Request) {
	sub := strings.TrimPrefix(r.URL.EscapedPath(), mediaPrefix)
	ok, known := mediaproxy.Find(r.Method, sub)
	switch {
	case !known:
		writeError(w, http.StatusNotFound, "not_found", "no such endpoint")
		return
	case !ok:
		writeError(w, http.StatusMethodNotAllowed, "method_not_allowed", r.Method+" not allowed here")
		return
	}
	sess, ok := s.check(w, r, true)
	if !ok {
		return
	}
	if s.Media == nil {
		writeError(w, http.StatusServiceUnavailable, "media_unavailable", "the media server is not installed")
		return
	}
	var err error
	if unsafeMethod(r.Method) {
		if ct := r.Header.Get("Content-Type"); ct != "" && !strings.HasPrefix(ct, "application/json") {
			writeError(w, http.StatusUnsupportedMediaType, "bad_request", "send application/json")
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, maxJSON)
		defer func() { s.audit(r, sess, "media", err, "method", r.Method, "path", sub) }()
	}
	s.Media.Forward(w, r, sess.User, sub, func(e error) {
		err = e
		if errors.Is(e, mediaproxy.ErrDown) {
			writeError(w, http.StatusServiceUnavailable, "media_unavailable", "the media server does not answer")
			return
		}
		s.log().Error("media server", "err", e)
		writeError(w, http.StatusBadGateway, "media_failed", "the media server failed")
	})
}

// peopleChanged tells the media server soon; password is the user whose
// password is new ("" when nobody's is).
func (s *Server) peopleChanged(password string) {
	if s.Media == nil {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		if password != "" {
			if err := s.Media.PasswordChanged(ctx, password); err != nil {
				s.log().Warn("media server: new password", "user", password, "err", err)
			}
		}
		s.tellPeople(ctx)
	}()
}

// tellPeople sends the people who may use the films.
func (s *Server) tellPeople(ctx context.Context) {
	if s.Media == nil || s.Accounts == nil {
		return
	}
	resp, err := s.Accounts.Do(ctx, privhelper.Request{Op: privhelper.OpUsers})
	if err != nil {
		s.log().Warn("media server: list of users", "err", err)
		return
	}
	people := []mediaproxy.User{}
	for _, u := range resp.Users {
		if u.Admin || u.NAS {
			people = append(people, mediaproxy.User{Name: u.Name, Admin: u.Admin})
		}
	}
	if err := s.Media.SetUsers(ctx, people); err != nil {
		s.log().Debug("media server: users", "err", err)
	}
}

// KeepMedia tells the media server who the people are until ctx ends.
func (s *Server) KeepMedia(ctx context.Context) {
	t := time.NewTicker(peopleEvery)
	defer t.Stop()
	for {
		once, cancel := context.WithTimeout(ctx, 30*time.Second)
		s.tellPeople(once)
		cancel()
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}
