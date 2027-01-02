// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// The way from a fresh system to the first film on a phone (DIST-052). What is
// done is found out, not ticked off: the steps can be left and gone on with
// from any device, and count when they were done on other pages too.
const (
	StepStorage = "storage" // a pool of the disks, or a media archive
	StepFilms   = "films"   // a library with files
	StepFolder  = "folder"  // a shared folder to put them in from a computer
	StepPhone   = "phone"   // a phone or a TV that is signed in, with a code or a password
)

var firstSteps = []string{StepStorage, StepFilms, StepFolder, StepPhone}

// States of a step.
const (
	StepDone    = "done"
	StepTodo    = "todo"
	StepSkipped = "skipped"
	// StepNone: there is nothing to do it with, as storage without a free disk.
	StepNone = "none"
	// StepUnknown: who knows it does not answer.
	StepUnknown = "unknown"
)

// FirstStep is a step with its state.
type FirstStep struct {
	ID    string `json:"id"`
	State string `json:"state"`
	// Count: free disks (storage), libraries that are still empty (films): 1 on a
	// fresh server, its folder for films is there.
	Count int `json:"count,omitempty"`
}

// stepsFile is what people said and what was seen done: a pool removed a year
// later does not bring the first steps back.
type stepsFile struct {
	Done    []string `json:"done,omitempty"`
	Skipped []string `json:"skipped,omitempty"`
	Hidden  bool     `json:"hidden,omitempty"`
	// Library: the first library was there or was made (FirstFilms).
	Library bool `json:"library,omitempty"`
}

func (s *Server) loadSteps() (f stepsFile) {
	b, err := os.ReadFile(s.FirstSteps)
	if err == nil {
		err = json.Unmarshal(b, &f)
	}
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		s.log().Warn("first steps", "err", err)
		return stepsFile{}
	}
	return f
}

func (s *Server) saveSteps(f stepsFile) error {
	b, err := json.Marshal(f)
	if err != nil {
		return err
	}
	return samba.WriteAtomic(s.FirstSteps, b, 0o600)
}

// lookAtStep finds out how a step is.
func (s *Server) lookAtStep(r *http.Request, sess *auth.Session, id string) FirstStep {
	out := FirstStep{ID: id, State: StepTodo}
	done := func(ok bool, err error) FirstStep {
		switch {
		case err != nil:
			out.State = StepUnknown
		case ok:
			out.State = StepDone
		}
		return out
	}
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	switch id {
	case StepStorage:
		if len(s.poolList()) > 0 || len(s.knownArchives()) > 0 {
			return done(true, nil)
		}
		rep, err := s.listDisks(ctx)
		if err != nil {
			return done(false, err)
		}
		if out.Count = len(candidates(rep, s.takenLately(r))); out.Count == 0 {
			out.State = StepNone
		}
		return out
	case StepFilms:
		var l struct {
			Libraries []struct {
				Files int64 `json:"files"`
			} `json:"libraries"`
		}
		err := s.askMedia(ctx, sess.User, "libraries/status", &l)
		for _, x := range l.Libraries {
			if x.Files > 0 {
				return done(true, err)
			}
		}
		out.Count = len(l.Libraries)
		return done(false, err)
	case StepFolder:
		if s.Accounts == nil {
			return done(false, errors.New("no helper"))
		}
		if len(s.poolList()) == 0 {
			// A shared folder lives on a pool.
			out.State = StepNone
			return out
		}
		resp, err := s.Accounts.Do(ctx, privhelper.Request{Op: privhelper.OpSharingGet})
		return done(err == nil && resp.Settings != nil && len(resp.Settings.Folders) > 0, err)
	case StepPhone:
		var d struct {
			Devices []struct {
				Kind    string `json:"kind"`
				Revoked *int64 `json:"revoked_ms"`
			} `json:"devices"`
		}
		err := s.askMedia(ctx, sess.User, "devices", &d)
		for _, x := range d.Devices {
			if x.Kind != "server" && x.Revoked == nil {
				return done(true, nil)
			}
		}
		if err != nil {
			return done(false, err)
		}
		// Who typed a name and a password is no paired device, but is in.
		var u struct {
			Users []struct {
				Sessions int `json:"sessions"`
			} `json:"users"`
		}
		err = s.askMedia(ctx, sess.User, "users", &u)
		for _, x := range u.Users {
			if x.Sessions > 0 {
				return done(true, nil)
			}
		}
		return done(false, err)
	}
	return out
}

func (s *Server) poolList() []storage.Pool {
	if s.pools != nil {
		return s.pools()
	}
	return storage.List(storage.DefaultPaths)
}

func (s *Server) askMedia(ctx context.Context, user, path string, out any) error {
	if s.Media == nil {
		return errors.New("no media server")
	}
	return s.Media.Do(ctx, user, http.MethodGet, path, nil, out)
}

// firstStepsInfo is GET /api/v1/first-steps.
func (s *Server) firstStepsInfo(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.stepsMu.Lock()
	defer s.stepsMu.Unlock()
	s.answerSteps(w, r, sess, s.loadSteps())
}

// answerSteps under stepsMu.
func (s *Server) answerSteps(w http.ResponseWriter, r *http.Request, sess *auth.Session, f stepsFile) {
	steps, next, seen := []FirstStep{}, "", false
	for _, id := range firstSteps {
		x := FirstStep{ID: id, State: StepDone}
		if !slices.Contains(f.Done, id) {
			if x = s.lookAtStep(r, sess, id); x.State == StepDone {
				f.Done, seen = append(f.Done, id), true
			}
		}
		if x.State != StepDone && slices.Contains(f.Skipped, id) {
			x.State = StepSkipped
		}
		if x.State == StepTodo && next == "" {
			next = id
		}
		steps = append(steps, x)
	}
	if seen {
		if err := s.saveSteps(f); err != nil {
			s.log().Warn("first steps", "err", err)
		}
	}
	finished := !slices.ContainsFunc(steps, func(x FirstStep) bool { return x.State == StepTodo || x.State == StepUnknown })
	writeJSON(w, http.StatusOK, map[string]any{"steps": steps, "next": next, "finished": finished, "hidden": f.Hidden})
}

// setFirstSteps is PUT /api/v1/first-steps: what to skip, and whether the
// steps are shown at all. What is missing stays.
func (s *Server) setFirstSteps(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Skipped *[]string `json:"skipped"`
		Hidden  *bool     `json:"hidden"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	s.stepsMu.Lock()
	defer s.stepsMu.Unlock()
	f := s.loadSteps()
	if req.Skipped != nil {
		for _, id := range *req.Skipped {
			if !slices.Contains(firstSteps, id) {
				writeError(w, http.StatusBadRequest, "bad_request", "no such step")
				return
			}
		}
		f.Skipped = slices.Compact(slices.Sorted(slices.Values(*req.Skipped)))
	}
	if req.Hidden != nil {
		f.Hidden = *req.Hidden
	}
	if err := s.saveSteps(f); err != nil {
		s.systemError(w, err)
		return
	}
	s.answerSteps(w, r, sess, f)
}
