// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
)

// notices is GET /api/v1/notices (DIST-016): disk failures, SMART, scrub,
// free space; newest first.
func (s *Server) notices(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	if s.Notices == nil {
		writeJSON(w, http.StatusOK, map[string]any{"notices": []any{}})
		return
	}
	list, err := s.Notices.List()
	if err != nil {
		s.systemError(w, err)
		return
	}
	if list == nil {
		writeJSON(w, http.StatusOK, map[string]any{"notices": []any{}})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"notices": list})
}

// readNotice is POST /api/v1/notices/{id}/read.
func (s *Server) readNotice(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if s.Notices == nil {
		writeError(w, http.StatusNotFound, "not_found", "no notices")
		return
	}
	id := r.PathValue("id")
	err := s.Notices.MarkRead(id)
	s.audit(r, sess, "notice_read", err, "id", id)
	if err != nil {
		writeError(w, http.StatusNotFound, "not_found", err.Error())
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
