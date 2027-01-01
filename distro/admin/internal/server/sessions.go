// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"
	"os/user"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
)

// Who is logged in to the web control and who was (DIST-067). An
// administrator sees everybody, a person only themselves.

type sessionView struct {
	ID       string    `json:"id"`
	User     string    `json:"user"`
	Role     auth.Role `json:"role"`
	Addr     string    `json:"addr"`
	Agent    string    `json:"agent,omitempty"`
	Created  time.Time `json:"created"`
	LastSeen time.Time `json:"last_seen"`
	// Current: the one that asks.
	Current bool `json:"current"`
}

// whose sessions sess may see and end: "" is everybody's.
func whose(sess *auth.Session) string {
	if sess.Role == auth.RoleAdmin {
		return ""
	}
	return sess.User
}

func (s *Server) listSessions(w http.ResponseWriter, _ *http.Request, sess *auth.Session) {
	out := []sessionView{}
	for _, x := range s.Sessions.List(whose(sess)) {
		out = append(out, sessionView{ID: x.ID, User: x.User, Role: x.Role, Addr: x.Addr, Agent: x.Agent,
			Created: x.Created, LastSeen: x.LastSeen, Current: x.ID == sess.ID})
	}
	writeJSON(w, http.StatusOK, map[string]any{"sessions": out, "logins": s.Logins.List(whose(sess))})
}

// endSession is DELETE /api/v1/sessions/{id}.
func (s *Server) endSession(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	gone, ok := s.Sessions.End(r.PathValue("id"), whose(sess))
	if !ok {
		writeError(w, http.StatusNotFound, "not_found", "no such session")
		return
	}
	s.audit(r, sess, "session end", nil, "of", gone.User, "addr_of", gone.Addr)
	w.WriteHeader(http.StatusNoContent)
}

// endSessions is DELETE /api/v1/sessions?user=NAME: every session of a
// person, oneself by default, but the one that asks.
func (s *Server) endSessions(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name := r.URL.Query().Get("user")
	if name == "" {
		name = sess.User
	}
	if name != sess.User && sess.Role != auth.RoleAdmin {
		writeError(w, http.StatusForbidden, "forbidden", "administrators only")
		return
	}
	keep := ""
	if c, err := r.Cookie(CookieName); err == nil {
		keep = c.Value
	}
	n := s.Sessions.RevokeUser(name, keep)
	s.audit(r, sess, "sessions end", nil, "of", name, "ended", n)
	writeJSON(w, http.StatusOK, map[string]int{"ended": n})
}

// noteLogin writes a log-in or a wrong password down.
func (s *Server) noteLogin(r *http.Request, name string, failed bool) {
	n := auth.Login{Time: s.now(), User: name, Addr: peerIP(r), Agent: auth.CleanAgent(r.UserAgent())}
	if failed {
		n.Failed = 1
		known := s.Known
		if known == nil {
			known = func(name string) bool { _, err := user.Lookup(name); return err == nil }
		}
		if !known(name) {
			n.User = ""
		}
	}
	if err := s.Logins.Add(n); err != nil {
		s.log().Warn("list of log-ins", "err", err)
	}
}

// --- SSH keys ---

type sshKeyRequest struct {
	User          string `json:"user"`
	Key           string `json:"key"`
	ID            string `json:"id"`
	AdminPassword string `json:"admin_password"`
}

func (s *Server) addSSHKey(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.changeSSHKey(w, r, sess, privhelper.OpSSHKeyAdd, func(q sshKeyRequest) string { return q.Key })
}

func (s *Server) removeSSHKey(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.changeSSHKey(w, r, sess, privhelper.OpSSHKeyRemove, func(q sshKeyRequest) string { return q.ID })
}

func (s *Server) changeSSHKey(w http.ResponseWriter, r *http.Request, sess *auth.Session, op string, key func(sshKeyRequest) string) {
	var req sshKeyRequest
	if !readJSON(w, r, &req) {
		return
	}
	if req.User == "" {
		req.User = sess.User
	}
	if !validName(w, req.User) {
		return
	}
	if key(req) == "" {
		writeError(w, http.StatusBadRequest, "bad_request", "not_a_key")
		return
	}
	resp, ok := s.doAsAdmin(w, r, sess, privhelper.Request{Op: op, User: req.User, Key: key(req), ActorPassword: req.AdminPassword})
	if !ok {
		return
	}
	out := sshResponse{PortOpen: s.sshPortOpen(r.Context())}
	if resp.SSH != nil {
		out.SSHState = *resp.SSH
	}
	writeJSON(w, http.StatusOK, out)
}
