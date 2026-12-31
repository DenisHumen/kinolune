// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"net/http"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Media archives: disks of different sizes, one of them protects the others
// (DIST-023). They are made on the same page as pools, with a goal of their
// own; the helper checks everything again as root.

// GoalArchive is the goal of POST /api/v1/storage/plan and /pools that makes
// a media archive.
const GoalArchive = "archive"

// knownArchives are the connected ones; tests bring their own.
func (s *Server) knownArchives() []archive.Archive {
	if s.archives != nil {
		return s.archives()
	}
	return archive.List(archive.DefaultPaths)
}

// archiveStates asks the helper; without an answer the archives are listed
// with the state "unknown".
func (s *Server) archiveStates(ctx context.Context, wait time.Duration) []archive.Status {
	all := s.knownArchives()
	out := make([]archive.Status, 0, len(all))
	if len(all) == 0 {
		return out
	}
	if s.Storage != nil {
		ctx, cancel := context.WithTimeout(ctx, wait)
		defer cancel()
		resp, err := s.Storage.Do(ctx, privhelper.Request{Op: privhelper.OpArchives})
		if err == nil {
			return append(out, resp.Archives...)
		}
		s.log().Warn("archives", "err", err)
	}
	for _, a := range all {
		out = append(out, archive.Status{Archive: a, State: "unknown", Progress: -1, Disks: []archive.DiskStatus{}})
	}
	return out
}

// archivePlan is the plan of an archive in the form of a pool's.
func archivePlan(disks []StorageCandidate) (map[string]any, error) {
	sizes := make([]uint64, len(disks))
	for i, d := range disks {
		sizes[i] = d.Size
	}
	plan, err := archive.Compute(sizes)
	if err != nil {
		return nil, err
	}
	return map[string]any{
		"plan":   map[string]any{"goal": GoalArchive, "capacity": plan.Capacity, "tolerates": 1, "unused": 0, "parity": disks[plan.Parity].ID},
		"layout": GoalArchive,
	}, nil
}

type archiveRequest struct {
	// Disk is a candidate id; Slot: the disk whose place it takes.
	Disk          string `json:"disk"`
	Slot          string `json:"slot"`
	EraseCopies   bool   `json:"erase_copies"`
	AdminPassword string `json:"admin_password"`
}

// archiveDisk gives an archive a disk: one more, or in place of another.
func (s *Server) archiveDisk(op string) func(http.ResponseWriter, *http.Request, *auth.Session) {
	return func(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
		name, ok := poolName(w, r)
		var q archiveRequest
		if !ok || !readJSON(w, r, &q) {
			return
		}
		disks, ok := s.chosen(w, r, []string{q.Disk})
		if !ok {
			return
		}
		s.archiveDo(w, r, sess, privhelper.Request{Op: op, Pool: name, Slot: q.Slot, Disks: []string{disks[0].Device},
			EraseCopies: q.EraseCopies, ActorPassword: q.AdminPassword}, true, http.StatusAccepted)
	}
}

func (s *Server) archiveDo(w http.ResponseWriter, r *http.Request, sess *auth.Session, req privhelper.Request, withPassword bool, status int) {
	if resp, ok := s.ask(w, r, sess, s.Storage, req, withPassword); ok {
		out := map[string]any{"archive": req.Pool}
		for _, a := range resp.Archives {
			if a.Name == req.Pool {
				out["status"] = a
			}
		}
		writeJSON(w, status, out)
	}
}

// renameArchive is PUT /api/v1/storage/archives/{name}.
func (s *Server) renameArchive(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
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
	s.archiveDo(w, r, sess, privhelper.Request{Op: privhelper.OpArchiveTitle, Pool: name, Title: q.Title}, false, http.StatusOK)
}

// syncArchive is POST /api/v1/storage/archives/{name}/sync: protect new files
// now. Forget: also when many files are gone, which cannot be brought back
// after that, so with the password.
func (s *Server) syncArchive(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name, ok := poolName(w, r)
	var q struct {
		passwordRequest
		Forget bool `json:"forget"`
	}
	if ok && readJSON(w, r, &q) {
		s.archiveDo(w, r, sess, privhelper.Request{Op: privhelper.OpArchiveSync, Pool: name, Erase: q.Forget, ActorPassword: q.AdminPassword}, q.Forget, http.StatusAccepted)
	}
}

// detachArchive is POST /api/v1/storage/archives/{name}/detach.
func (s *Server) detachArchive(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name, ok := poolName(w, r)
	var q passwordRequest
	if ok && readJSON(w, r, &q) {
		s.archiveDo(w, r, sess, privhelper.Request{Op: privhelper.OpArchiveDetach, Pool: name, ActorPassword: q.AdminPassword}, true, http.StatusOK)
	}
}

// eraseArchive is DELETE /api/v1/storage/archives/{name}: the person has
// typed its name, and gives the password.
func (s *Server) eraseArchive(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name, ok := poolName(w, r)
	var q struct {
		passwordRequest
		Confirm string `json:"confirm"`
	}
	if !ok || !readJSON(w, r, &q) {
		return
	}
	for _, a := range s.knownArchives() {
		if a.Name == name && q.Confirm != a.Label() {
			writeError(w, http.StatusBadRequest, "bad_request", "confirm")
			return
		}
	}
	s.archiveDo(w, r, sess, privhelper.Request{Op: privhelper.OpArchiveErase, Pool: name, ActorPassword: q.AdminPassword}, true, http.StatusOK)
}

// foundArchives is GET /api/v1/storage/archives/found.
func (s *Server) foundArchives(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpArchiveFound}, false); ok {
		if resp.FoundArchives == nil {
			resp.FoundArchives = []archive.Found{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"archives": resp.FoundArchives})
	}
}

// attachArchive is POST /api/v1/storage/archives/attach.
func (s *Server) attachArchive(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var q struct {
		passwordRequest
		UUID string `json:"uuid"`
		Name string `json:"name"`
	}
	if !readJSON(w, r, &q) {
		return
	}
	if err := storage.ValidName(q.Name); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return
	}
	s.archiveDo(w, r, sess, privhelper.Request{Op: privhelper.OpArchiveAttach, Pool: q.Name, UUID: q.UUID, ActorPassword: q.AdminPassword}, true, http.StatusCreated)
}
