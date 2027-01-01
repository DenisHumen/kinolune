// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/ups"
)

// The uninterruptible power supply (DIST-076).

type upsResponse struct {
	// UPS is null without one.
	UPS      *ups.Status  `json:"ups"`
	Settings ups.Settings `json:"settings"`
}

func (s *Server) upsPaths() (dir, settings string) {
	dir, settings = s.UPSDir, s.UPSSettings
	if dir == "" {
		dir = ups.RunDir
	}
	if settings == "" {
		settings = ups.SettingsPath
	}
	return dir, settings
}

func (s *Server) upsStatus(w http.ResponseWriter, _ *http.Request, _ *auth.Session) {
	dir, settings := s.upsPaths()
	st, err := ups.ReadStatus(dir)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, upsResponse{UPS: st, Settings: ups.LoadSettings(settings)})
}

func (s *Server) setUPS(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req ups.Settings
	if !readJSON(w, r, &req) {
		return
	}
	if err := req.Validate(); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return
	}
	if _, ok := s.do(w, r, sess, privhelper.Request{Op: privhelper.OpUPSSet, UPS: &req}, true); !ok {
		return
	}
	s.upsStatus(w, r, sess)
}
