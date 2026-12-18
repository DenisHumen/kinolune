// SPDX-License-Identifier: MPL-2.0

package api

import (
	"context"
	"net/http"
)

// SessionAction is the polkit action of the session socket (DIST-036):
// org.kinolune.os-update.policy; the rule 50-kinolune-os-update.rules grants
// it to an active local session of a member of the "kinolune" group, and
// nobody else (the action's defaults are "no", so nothing asks a password).
const SessionAction = "org.kinolune.os-update.manage"

// Authorizer decides whether the peer of a session-socket connection may
// change the system.
type Authorizer interface {
	Allowed(ctx context.Context, c Cred) (bool, error)
}

// SessionHandler is the API of /run/alpha-updated/session.sock for the user
// of the Kinolune session on the device's own screen (DIST-036): the status,
// check, download, install (now or in the window), cancel and roll back.
// Not the settings: channel, automatic mode and window stay with the admin.
// Every change is asked of auth with the peer's credentials.
//
//	GET  /healthz
//	GET  /v1/status
//	POST /v1/update/check
//	POST /v1/update/download
//	POST /v1/update/apply      {"when": "now" | "maintenance"}
//	DELETE /v1/update/apply
//	POST /v1/rollback          {"reboot": true}
func (s *Server) SessionHandler(auth Authorizer) http.Handler {
	full := s.Handler()
	mux := http.NewServeMux()
	for _, route := range []string{"GET /healthz", "GET /v1/status", "GET /v1/update"} {
		mux.Handle(route, full)
	}
	for _, route := range []string{
		"POST /v1/update/check", "POST /v1/update/download",
		"POST /v1/update/apply", "DELETE /v1/update/apply", "POST /v1/rollback",
	} {
		mux.Handle(route, s.authorized(auth, full))
	}
	return mux
}

// authorized lets a request through when auth allows its peer.
func (s *Server) authorized(auth Authorizer, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, ok := r.Context().Value(credKey{}).(Cred)
		allowed := false
		var err error
		if ok && auth != nil {
			allowed, err = auth.Allowed(r.Context(), c)
		}
		if !allowed {
			if s.Log != nil {
				attrs := []any{"method", r.Method, "path", r.URL.Path, "known_peer", ok}
				if ok {
					attrs = append(attrs, "uid", c.UID, "pid", c.PID)
				}
				if err != nil {
					attrs = append(attrs, "err", err)
				}
				s.Log.Warn("session request refused", attrs...)
			}
			writeJSON(w, http.StatusForbidden, map[string]string{
				"error": "only the active local session of the Kinolune user may do this", "code": "forbidden"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

// NewSessionHTTPServer is NewHTTPServer for the session socket.
func (s *Server) NewSessionHTTPServer(auth Authorizer) *http.Server {
	srv := s.NewHTTPServer()
	srv.Handler = s.SessionHandler(auth)
	return srv
}
