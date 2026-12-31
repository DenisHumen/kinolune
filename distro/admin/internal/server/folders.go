// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Shared folders on the pools (DIST-047). The helper checks everything again.

type folderRequest struct {
	Name     string            `json:"name"`
	Pool     string            `json:"pool"`
	Everyone string            `json:"everyone"`
	People   map[string]string `json:"people"`
	Trash    bool              `json:"trash"`
	Versions bool              `json:"versions"`
	// Adopt the files that a removed folder of this name left.
	Adopt bool `json:"adopt"`
}

func (q folderRequest) folder() *samba.Folder {
	return &samba.Folder{Name: q.Name, Pool: q.Pool, Everyone: q.Everyone, People: q.People, Trash: q.Trash, Versions: q.Versions}
}

func folderID(w http.ResponseWriter, r *http.Request) (string, bool) {
	id := r.PathValue("id")
	if !samba.ValidFolderID(id) {
		writeError(w, http.StatusNotFound, "not_found", "no such folder")
		return "", false
	}
	return id, true
}

func (s *Server) folderDo(w http.ResponseWriter, r *http.Request, sess *auth.Session, req privhelper.Request, status int) {
	if resp, ok := s.ask(w, r, sess, s.Storage, req, false); ok {
		writeJSON(w, status, sharingOf(resp))
	}
}

func (s *Server) createFolder(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req folderRequest
	if !readJSON(w, r, &req) {
		return
	}
	s.folderDo(w, r, sess, privhelper.Request{Op: privhelper.OpFolderCreate, Folder: req.folder(), Adopt: req.Adopt}, http.StatusCreated)
}

func (s *Server) setFolder(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := folderID(w, r)
	var req folderRequest
	if !ok || !readJSON(w, r, &req) {
		return
	}
	f := req.folder()
	f.ID = id
	s.folderDo(w, r, sess, privhelper.Request{Op: privhelper.OpFolderSet, Folder: f}, http.StatusOK)
}

func (s *Server) moveFolder(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := folderID(w, r)
	var req struct {
		Pool string `json:"pool"`
	}
	if !ok || !readJSON(w, r, &req) {
		return
	}
	s.folderDo(w, r, sess, privhelper.Request{Op: privhelper.OpFolderMove, Folder: &samba.Folder{ID: id, Pool: req.Pool}}, http.StatusAccepted)
}

// deleteFolder: the files stay unless erase_files is set, which needs the
// administrator's password.
func (s *Server) deleteFolder(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := folderID(w, r)
	var req struct {
		EraseFiles    bool   `json:"erase_files"`
		AdminPassword string `json:"admin_password"`
	}
	if !ok || !readJSON(w, r, &req) {
		return
	}
	ask := privhelper.Request{Op: privhelper.OpFolderDelete, Folder: &samba.Folder{ID: id}, Erase: req.EraseFiles}
	ask.ActorPassword = req.AdminPassword
	if resp, ok := s.ask(w, r, sess, s.Storage, ask, req.EraseFiles); ok {
		writeJSON(w, http.StatusOK, sharingOf(resp))
	}
}
