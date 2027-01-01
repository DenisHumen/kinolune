// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

func (s *Server) notifyState(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpNotify}, false); ok {
		writeJSON(w, http.StatusOK, resp.Notify)
	}
}

// setNotify is PUT /api/v1/notify: where notices go (DIST-073).
func (s *Server) setNotify(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req notify.Settings
	if !readJSON(w, r, &req) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpNotifySet, Notify: &req}, false); ok {
		writeJSON(w, http.StatusOK, resp.Notify)
	}
}

// testNotify is POST /api/v1/notify/test.
func (s *Server) testNotify(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		By       string          `json:"by"`
		Settings notify.Settings `json:"settings"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpNotifyTest, By: req.By, Notify: &req.Settings}, false); ok {
		out := map[string]string{}
		if resp.Notify != nil && resp.Notify.Error != "" {
			out["error"] = resp.Notify.Error
		}
		writeJSON(w, http.StatusOK, out)
	}
}
