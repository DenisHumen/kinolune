// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"net/http"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// Wi-Fi and the check of the connection (DIST-071).

func (s *Server) wifi(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	s.wifiState(w, r, false)
}

func (s *Server) scanWifi(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	s.wifiState(w, r, true)
}

func (s *Server) wifiState(w http.ResponseWriter, r *http.Request, scan bool) {
	st, err := s.Network.Wifi(r.Context(), scan)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) connectWifi(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req system.WifiRequest
	if !readJSON(w, r, &req) {
		return
	}
	t, err := s.Network.ConnectWifi(r.Context(), req)
	s.audit(r, sess, "wifi_connect", err, "id", req.ID, "ssid", req.SSID)
	s.wifiTrial(w, http.StatusAccepted, t, err)
}

func (s *Server) keepWifi(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	t, err := s.Network.KeepWifi(r.Context())
	s.audit(r, sess, "wifi_keep", err)
	s.wifiTrial(w, http.StatusOK, t, err)
}

func (s *Server) revertWifi(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	t, err := s.Network.RevertWifi(r.Context())
	s.audit(r, sess, "wifi_revert", err)
	s.wifiTrial(w, http.StatusOK, t, err)
}

func (s *Server) wifiTrial(w http.ResponseWriter, status int, t *system.WifiTrial, err error) {
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, status, t)
}

func (s *Server) forgetWifi(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id := r.PathValue("uuid")
	if !uuidRE.MatchString(id) {
		writeError(w, http.StatusBadRequest, "bad_request", "connection UUID expected")
		return
	}
	err := s.Network.ForgetWifi(r.Context(), id)
	s.audit(r, sess, "wifi_forget", err, "uuid", id)
	if err != nil {
		s.systemError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) checkNetwork(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	c, err := s.Network.CheckNetwork(r.Context(), func(ctx context.Context) (bool, int, error) {
		if s.Backups == nil {
			return false, 0, privhelper.ErrUnavailable
		}
		resp, err := s.Backups.Do(ctx, privhelper.Request{Op: privhelper.OpNetProbe, Actor: sess.User})
		if err != nil {
			return false, 0, err
		}
		if resp.NetProbe == nil {
			return false, 0, privhelper.ErrUnavailable
		}
		return resp.NetProbe.OK, resp.NetProbe.MS, nil
	})
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, c)
}
