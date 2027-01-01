// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// The page of a person (DIST-075).

// setUserFolders is PUT /api/v1/users/{name}/folders: the access of one
// person to many folders, in one step.
func (s *Server) setUserFolders(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name := r.PathValue("name")
	var req struct {
		Folders map[string]string `json:"folders"`
	}
	if !validName(w, name) || !readJSON(w, r, &req) {
		return
	}
	if len(req.Folders) == 0 {
		writeError(w, http.StatusBadRequest, "bad_request", "folders is required")
		return
	}
	resp, ok := s.do(w, r, sess, privhelper.Request{Op: privhelper.OpUserFolders, User: name, Access: req.Folders}, true)
	if !ok {
		return
	}
	writeJSON(w, http.StatusOK, sharingOf(resp))
}

// userComputers is GET /api/v1/users/{name}/computers: who has the shared
// folders open now. The devices of the media server are its own
// (GET /api/v1/media/devices).
func (s *Server) userComputers(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name := r.PathValue("name")
	if !validName(w, name) {
		return
	}
	resp, ok := s.do(w, r, sess, privhelper.Request{Op: privhelper.OpUserSMB, User: name}, false)
	if !ok {
		return
	}
	list := resp.SMB
	if list == nil {
		list = []privhelper.SMBClient{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"computers": list})
}

// signOutUser is POST /api/v1/users/{name}/sign-out: on every device, but not
// in the browser that asks. A computer that keeps the password connects again
// by itself: to keep somebody out, give them a new password.
func (s *Server) signOutUser(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name := r.PathValue("name")
	if !validName(w, name) {
		return
	}
	if _, ok := s.do(w, r, sess, privhelper.Request{Op: privhelper.OpUserSMBEnd, User: name}, true); !ok {
		return
	}
	keep := ""
	if c, err := r.Cookie(CookieName); err == nil {
		keep = c.Value
	}
	n := s.Sessions.RevokeUser(name, keep)
	films := true
	if s.Media != nil {
		if err := s.Media.PasswordChanged(r.Context(), name); err != nil {
			s.log().Warn("media server: signing devices out", "user", name, "err", err)
			films = false
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"ended": n, "media": films})
}
