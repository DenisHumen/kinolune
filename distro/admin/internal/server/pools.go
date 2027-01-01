// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Everything about a pool that has files (DIST-046). The helper checks
// everything again as root.

func poolName(w http.ResponseWriter, r *http.Request) (string, bool) {
	name := r.PathValue("name")
	if err := storage.ValidName(name); err != nil {
		writeError(w, http.StatusNotFound, "not_found", "no such pool")
		return "", false
	}
	return name, true
}

type changeRequest struct {
	// Goal "": as it is. Disks: candidate ids to add; Remove: devids.
	Goal          string   `json:"goal"`
	Disks         []string `json:"disks"`
	Remove        []int    `json:"remove"`
	EraseCopies   bool     `json:"erase_copies"`
	AdminPassword string   `json:"admin_password"`
}

func (s *Server) changeOf(w http.ResponseWriter, r *http.Request, op string) (req privhelper.Request, ok bool) {
	name, ok := poolName(w, r)
	var q changeRequest
	if !ok || !readJSON(w, r, &q) {
		return req, false
	}
	req = privhelper.Request{Op: op, Pool: name, Goal: q.Goal, Devids: q.Remove, EraseCopies: q.EraseCopies, ActorPassword: q.AdminPassword}
	if len(q.Disks) > 0 {
		disks, ok := s.chosen(w, r, q.Disks)
		if !ok {
			return req, false
		}
		for _, d := range disks {
			req.Disks = append(req.Disks, d.Device)
		}
	}
	return req, true
}

// planPoolChange is POST /api/v1/storage/pools/{name}/plan.
func (s *Server) planPoolChange(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	req, ok := s.changeOf(w, r, privhelper.OpPoolPlan)
	if !ok {
		return
	}
	req.ActorPassword = ""
	if resp, ok := s.ask(w, r, sess, s.Storage, req, false); ok {
		writeJSON(w, http.StatusOK, map[string]any{"plan": resp.ChangePlan})
	}
}

// changePool is POST /api/v1/storage/pools/{name}/change.
func (s *Server) changePool(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if req, ok := s.changeOf(w, r, privhelper.OpPoolChange); ok {
		s.poolDo(w, r, sess, req, http.StatusAccepted)
	}
}

// poolDo asks for what needs an administrator's password.
func (s *Server) poolDo(w http.ResponseWriter, r *http.Request, sess *auth.Session, req privhelper.Request, status int) {
	// Unmounting waits for programs, new disks are erased: minutes.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(6 * time.Minute))
	if resp, ok := s.ask(w, r, sess, s.Storage, req, true); ok {
		out := map[string]any{"pool": req.Pool}
		if h, ok := resp.Health[req.Pool]; ok {
			out["health"] = h
		}
		if resp.ChangePlan != nil {
			out["plan"] = resp.ChangePlan
		}
		if resp.RecoveryKey != "" {
			out["recovery_key"] = resp.RecoveryKey
		}
		writeJSON(w, status, out)
	}
}

type passwordRequest struct {
	AdminPassword string `json:"admin_password"`
}

// simplePoolOp is an operation that needs the password alone.
func (s *Server) simplePoolOp(op string) func(http.ResponseWriter, *http.Request, *auth.Session) {
	return func(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
		name, ok := poolName(w, r)
		var q passwordRequest
		if ok && readJSON(w, r, &q) {
			s.poolDo(w, r, sess, privhelper.Request{Op: op, Pool: name, ActorPassword: q.AdminPassword}, http.StatusOK)
		}
	}
}

// renamePool is PUT /api/v1/storage/pools/{name}: what people call it.
func (s *Server) renamePool(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name, ok := poolName(w, r)
	var q struct {
		Title string `json:"title"`
	}
	if !ok || !readJSON(w, r, &q) {
		return
	}
	if err := storage.ValidTitle(q.Title); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", "title")
		return
	}
	if _, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpPoolTitle, Pool: name, Title: q.Title}, false); ok {
		writeJSON(w, http.StatusOK, map[string]any{"pool": name, "title": q.Title})
	}
}

// poolContents is GET /api/v1/storage/pools/{name}/contents.
func (s *Server) poolContents(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name, ok := poolName(w, r)
	if !ok {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpPoolContents, Pool: name}, false); ok {
		writeJSON(w, http.StatusOK, map[string]any{"contents": resp.Contents})
	}
}

// erasePool is DELETE /api/v1/storage/pools/{name}: the person has typed the
// name of the pool, and gives the password.
func (s *Server) erasePool(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name, ok := poolName(w, r)
	var q struct {
		passwordRequest
		Confirm string `json:"confirm"`
	}
	if !ok || !readJSON(w, r, &q) {
		return
	}
	for _, p := range storage.List(storage.DefaultPaths) {
		if p.Name == name && q.Confirm != p.Label() {
			writeError(w, http.StatusBadRequest, "bad_request", "confirm")
			return
		}
	}
	s.poolDo(w, r, sess, privhelper.Request{Op: privhelper.OpPoolErase, Pool: name, ActorPassword: q.AdminPassword}, http.StatusOK)
}

// foundPools is GET /api/v1/storage/found: pools on the disks that are not
// connected.
func (s *Server) foundPools(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpPoolFound}, false); ok {
		if resp.Found == nil {
			resp.Found = []storage.Found{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"pools": resp.Found})
	}
}

// attachPool is POST /api/v1/storage/attach.
func (s *Server) attachPool(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var q struct {
		passwordRequest
		UUID string `json:"uuid"`
		Name string `json:"name"`
		// RecoveryKey of an encrypted pool; Exposed: it may lie on a system
		// disk that is not encrypted (DIST-063).
		RecoveryKey string `json:"recovery_key"`
		Exposed     bool   `json:"exposed"`
	}
	if !readJSON(w, r, &q) {
		return
	}
	if err := storage.ValidName(q.Name); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return
	}
	s.poolDo(w, r, sess, privhelper.Request{Op: privhelper.OpPoolAttach, Pool: q.Name, UUID: q.UUID, Key: q.RecoveryKey, Exposed: q.Exposed, ActorPassword: q.AdminPassword}, http.StatusCreated)
}
