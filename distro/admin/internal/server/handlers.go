// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/authhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/desktop"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
)

func (s *Server) info(w http.ResponseWriter, r *http.Request) {
	out := map[string]any{
		"service":         "alpha-admin",
		"api_version":     1,
		"os_version":      s.Info.OSVersion,
		"tls_fingerprint": s.Info.TLSFingerprint,
		// The login screen shows the install language and the host name
		// before anyone logs in; neither is secret (mDNS and SMB announce
		// the host name).
		"language": s.installLanguage(),
		"hostname": s.hostname(),
	}
	if s.Info.Edition != "" {
		out["edition"] = s.Info.Edition
	}
	writeJSON(w, http.StatusOK, out)
}

// installLanguage is the language chosen in the installer ("" if unknown).
func (s *Server) installLanguage() string {
	if i := s.install(); i != nil {
		return i.Language
	}
	return ""
}

// install.json as it is now: the language may have been changed (DIST-068).
func (s *Server) install() *InstallInfo {
	if s.Info.InstallPath != "" {
		if i, err := LoadInstallInfo(s.Info.InstallPath); err == nil {
			return i
		}
	}
	return s.Info.Install
}

// hostname is the current host name ("" if it cannot be read).
func (s *Server) hostname() string {
	hn := s.Info.Hostname
	if hn == nil {
		hn = Hostname
	}
	name, _ := hn()
	return name
}

// --- sessions ---

// NotAdminCode is the stable error code for a user whose password is right
// but who is not in an admin group; the UI localizes by it.
const NotAdminCode = "not_admin"

// NotAdminMessage is the fallback text next to NotAdminCode.
const NotAdminMessage = "Нет прав администратора"

type loginRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
	// Files: a log-in of somebody who is no administrator is welcome, for
	// their own files (DIST-049).
	Files bool `json:"files,omitempty"`
}

type sessionResponse struct {
	User      string    `json:"user"`
	Role      auth.Role `json:"role"`
	CSRFToken string    `json:"csrf_token"`
	Created   time.Time `json:"created"`
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	// Login CSRF: a foreign page must not log the browser in as someone else.
	if !sameOrigin(r) {
		writeError(w, http.StatusForbidden, "csrf", "cross-origin request refused")
		return
	}
	if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json") {
		writeError(w, http.StatusUnsupportedMediaType, "bad_request", "send application/json")
		return
	}
	var req loginRequest
	if !readJSON(w, r, &req) {
		return
	}
	user := strings.TrimSpace(req.Username)
	addr := peerIP(r)
	if ok, wait := s.Limiter.Allow(user, addr); !ok {
		s.log().Warn("login throttled", "user", user, "addr", addr, "retry_after", wait.String())
		retryAfter(w, wait)
		writeError(w, http.StatusTooManyRequests, "locked", "too many attempts, try again later")
		return
	}
	id, err := s.Verifier.Verify(r.Context(), user, req.Password)
	if err != nil {
		if errors.Is(err, authhelper.ErrDenied) {
			lock := s.Limiter.Fail(user, addr)
			s.noteLogin(r, user, true)
			s.log().Warn("login failed", "user", user, "addr", addr, "lockout", lock.String())
			if lock > 0 {
				retryAfter(w, lock)
			}
			writeError(w, http.StatusUnauthorized, "invalid_credentials", "wrong user name or password")
			return
		}
		s.log().Error("login: auth helper", "err", err)
		writeError(w, http.StatusServiceUnavailable, "unavailable", "the password check is unavailable")
		return
	}
	s.Limiter.Success(user, addr)
	// The same password opens the shares (DIST-018), for every NAS user,
	// administrator or not.
	s.syncSamba(r, id.User, req.Password)
	// No session fixation: an old cookie of this browser is dropped.
	if c, err := r.Cookie(CookieName); err == nil {
		s.Sessions.Delete(c.Value)
	}
	// The system is managed by administrators only: a right password of an
	// ordinary user opens their files, or gets a clear answer.
	role := auth.RoleAdmin
	if !auth.IsAdmin(id.Groups, s.AdminGroups) {
		role = auth.RoleUser
	}
	if role == auth.RoleUser && !(req.Files && slices.Contains(id.Groups, samba.UsersGroup)) {
		s.log().Warn("login refused: not an administrator", "user", id.User, "addr", addr)
		writeError(w, http.StatusForbidden, NotAdminCode, NotAdminMessage)
		return
	}
	token, sess := s.Sessions.Create(id.User, id.UID, role, addr, id.Ticket, auth.CleanAgent(r.UserAgent()))
	http.SetCookie(w, &http.Cookie{
		Name: CookieName, Value: token, Path: "/",
		Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode,
	})
	s.noteLogin(r, id.User, false)
	s.log().Info("login", "user", id.User, "role", string(role), "addr", addr)
	writeJSON(w, http.StatusOK, sessionResponse{User: sess.User, Role: sess.Role, CSRFToken: sess.CSRF, Created: sess.Created})
}

func (s *Server) session(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	writeJSON(w, http.StatusOK, sessionResponse{User: sess.User, Role: sess.Role, CSRFToken: sess.CSRF, Created: sess.Created})
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if c, err := r.Cookie(CookieName); err == nil {
		s.Sessions.Delete(c.Value)
	}
	http.SetCookie(w, &http.Cookie{Name: CookieName, Value: "", Path: "/", MaxAge: -1, Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode})
	s.log().Info("logout", "user", sess.User, "addr", peerIP(r))
	w.WriteHeader(http.StatusNoContent)
}

// --- services ---

func (s *Server) listServices(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	units, err := s.Services.Units(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	if s.Info.Edition == desktop.Edition {
		units = slices.DeleteFunc(units, func(u system.UnitStatus) bool { return u.LoadState == "not-found" })
	}
	writeJSON(w, http.StatusOK, map[string]any{"services": units})
}

func (s *Server) getService(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	u, err := s.Services.Unit(r.Context(), r.PathValue("unit"))
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, u)
}

func (s *Server) restartService(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	unit := r.PathValue("unit")
	job, err := s.Services.Restart(r.Context(), unit)
	s.audit(r, sess, "restart", err, "unit", unit)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]string{"unit": unit, "job": job})
}

func (s *Server) journal(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	n := 100
	if v := r.URL.Query().Get("lines"); v != "" {
		i, err := strconv.Atoi(v)
		if err != nil || i < 1 || i > 1000 {
			writeError(w, http.StatusBadRequest, "bad_request", "lines must be 1…1000")
			return
		}
		n = i
	}
	entries, err := s.Services.Journal(r.Context(), r.PathValue("unit"), n)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"unit": r.PathValue("unit"), "entries": entries})
}

// --- network ---

var uuidRE = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

func (s *Server) networkStatus(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	st, err := s.Network.Status(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	st.AddressChange = s.Network.AddressChange(r.Context())
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) connections(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	c, err := s.Network.Connections(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"connections": c})
}

func (s *Server) connectionUp(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.connectionAction(w, r, sess, true)
}

func (s *Server) connectionDown(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.connectionAction(w, r, sess, false)
}

func (s *Server) connectionAction(w http.ResponseWriter, r *http.Request, sess *auth.Session, up bool) {
	id := r.PathValue("uuid")
	if !uuidRE.MatchString(id) {
		writeError(w, http.StatusBadRequest, "bad_request", "connection UUID expected")
		return
	}
	var err error
	action := "connection-down"
	if up {
		action = "connection-up"
		err = s.Network.Up(r.Context(), id)
	} else {
		err = s.Network.Down(r.Context(), id)
	}
	s.audit(r, sess, action, err, "uuid", id)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]any{"uuid": id, "active": up})
}

func (s *Server) wireless(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Enabled *bool `json:"enabled"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.Enabled == nil {
		writeError(w, http.StatusBadRequest, "bad_request", "enabled is required")
		return
	}
	err := s.Network.SetWireless(r.Context(), *req.Enabled)
	s.audit(r, sess, "wireless", err, "enabled", *req.Enabled)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"enabled": *req.Enabled})
}

// changeAddress tries new address settings (DIST-039). Two steps like a
// reboot; then the settings hold for a minute unless keepAddress comes.
func (s *Server) changeAddress(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id := r.PathValue("uuid")
	if !uuidRE.MatchString(id) {
		writeError(w, http.StatusBadRequest, "bad_request", "connection UUID expected")
		return
	}
	var req struct {
		system.AddressSettings
		Confirm string `json:"confirm"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	want := req.AddressSettings
	// Wrong values are told before the question.
	if err := s.Network.CheckAddress(r.Context(), id, want); err != nil {
		s.systemError(w, err)
		return
	}
	// The confirmation is for these values only.
	values, _ := json.Marshal(want)
	if !s.confirmedFor(w, r, sess, "network-address", id+" "+string(values), req.Confirm) {
		return
	}
	c, err := s.Network.ChangeAddress(r.Context(), id, want)
	s.audit(r, sess, "address", err, "uuid", id, "settings", string(values))
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]any{"address_change": c})
}

func (s *Server) keepAddress(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.endAddress(w, r, sess, "address-keep", s.Network.KeepAddress)
}

func (s *Server) revertAddress(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	s.endAddress(w, r, sess, "address-revert", s.Network.RevertAddress)
}

func (s *Server) endAddress(w http.ResponseWriter, r *http.Request, sess *auth.Session, action string, do func(context.Context) (*system.AddressChange, error)) {
	// Not r.Context(): going back may break this very connection, and half
	// of it is worse than none.
	c, err := do(context.WithoutCancel(r.Context()))
	s.audit(r, sess, action, err)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"address_change": c})
}

// --- firewall ---

func (s *Server) firewallStatus(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	st, err := s.Firewall.Status(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	if s.Info.Edition == desktop.Edition { // Cockpit is not in this image.
		st.Openings = slices.DeleteFunc(st.Openings, func(o system.OpeningStatus) bool { return o.Name == "cockpit" })
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) setOpening(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Open *bool `json:"open"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if req.Open == nil {
		writeError(w, http.StatusBadRequest, "bad_request", "open is required")
		return
	}
	name := r.PathValue("name")
	err := s.Firewall.SetOpening(r.Context(), name, *req.Open)
	s.audit(r, sess, "firewall", err, "opening", name, "open", *req.Open)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"name": name, "open": *req.Open})
}

// --- disks ---

var deviceRE = regexp.MustCompile(`^[a-z][a-z0-9]{1,31}$`)

func (s *Server) disks(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	rep, err := s.listDisks(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, rep)
}

func (s *Server) mount(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	dev := r.PathValue("device")
	if !deviceRE.MatchString(dev) {
		writeError(w, http.StatusBadRequest, "bad_request", "device name like sdb1 expected")
		return
	}
	where, err := s.Disks.Mount(r.Context(), dev)
	s.audit(r, sess, "mount", err, "device", dev, "where", where)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"device": "/dev/" + dev, "mount_point": where})
}

func (s *Server) unmount(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	dev := r.PathValue("device")
	if !deviceRE.MatchString(dev) {
		writeError(w, http.StatusBadRequest, "bad_request", "device name like sdb1 expected")
		return
	}
	err := s.Disks.Unmount(r.Context(), dev)
	s.audit(r, sess, "unmount", err, "device", dev)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"device": "/dev/" + dev})
}

// --- power ---

type pendingAction struct {
	action  string
	values  string // what exactly was agreed to
	session string // session CSRF token identifies the session
	expires time.Time
}

func (s *Server) powerStatus(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	inh, err := s.Power.Inhibitors(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"inhibitors": append(inh, s.ownWork(r.Context(), sess.User)...)})
}

// power is two-step: the first POST returns 409 confirmation_required with
// a one-time token and what is going on (a film playing, a storage being
// rebuilt, locks of logind); the second POST with {"confirm": token} within
// ConfirmTTL does it.
func (s *Server) power(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	action := r.PathValue("action")
	if action != "reboot" && action != "poweroff" {
		writeError(w, http.StatusNotFound, "not_found", "action must be reboot or poweroff")
		return
	}
	var req struct {
		Confirm string `json:"confirm"`
	}
	if r.ContentLength != 0 && !readJSON(w, r, &req) {
		return
	}
	if !s.confirmed(w, r, sess, action, req.Confirm) {
		return
	}
	var err error
	if action == "reboot" {
		err = s.Power.Reboot(r.Context())
	} else {
		err = s.Power.PowerOff(r.Context())
	}
	s.audit(r, sess, action, err)
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]string{"action": action, "status": "started"})
}

// confirmed is the two-step confirmation of what reboots or stops the
// server. Without a token it answers 409 confirmation_required with a new one
// (one use, bound to the session and the action, valid for ConfirmTTL) and
// what is going on; it returns true only for a token that matches.
func (s *Server) confirmed(w http.ResponseWriter, r *http.Request, sess *auth.Session, action, token string) bool {
	return s.confirmedFor(w, r, sess, action, "", token)
}

// confirmedFor is confirmed for an action with values: a token given for
// some does not confirm others.
func (s *Server) confirmedFor(w http.ResponseWriter, r *http.Request, sess *auth.Session, action, values, token string) bool {
	now := s.now()
	ttl := s.ConfirmTTL
	if ttl <= 0 {
		ttl = time.Minute
	}
	if token == "" {
		token := auth.RandomToken(16)
		s.mu.Lock()
		for k, p := range s.confirm {
			if now.After(p.expires) {
				delete(s.confirm, k)
			}
		}
		s.confirm[token] = pendingAction{action: action, values: values, session: sess.CSRF, expires: now.Add(ttl)}
		s.mu.Unlock()
		inh, err := s.Power.Inhibitors(r.Context())
		if err != nil {
			s.log().Warn(action+": inhibitors", "err", err)
			inh = []system.Inhibitor{}
		}
		writeJSON(w, http.StatusConflict, map[string]any{
			"error":         "confirmation_required",
			"message":       "repeat the request with this confirm token",
			"action":        action,
			"confirm_token": token,
			"expires_in":    int(ttl / time.Second),
			"inhibitors":    append(inh, s.ownWork(r.Context(), sess.User)...),
		})
		return false
	}
	s.mu.Lock()
	p, ok := s.confirm[token]
	delete(s.confirm, token)
	s.mu.Unlock()
	if !ok || p.action != action || p.values != values || p.session != sess.CSRF || now.After(p.expires) {
		writeError(w, http.StatusConflict, "confirmation_invalid", "confirmation expired or does not match, ask again")
		return false
	}
	return true
}

// --- updates (proxy to alpha-updated) ---

// confirmUpdate asks for the confirmation of an update request that reboots
// the server now (DIST-039): installing at once and rolling back. Installing
// in the maintenance window passes. It returns the body for the agent,
// without our "confirm".
func (s *Server) confirmUpdate(w http.ResponseWriter, r *http.Request, sess *auth.Session, route updproxy.Route, body []byte) ([]byte, bool) {
	if route.Method != http.MethodPost || (route.Path != "/apply" && route.Path != "/rollback") {
		return body, true
	}
	req := map[string]any{}
	if len(bytes.TrimSpace(body)) > 0 {
		if err := json.Unmarshal(body, &req); err != nil {
			writeError(w, http.StatusBadRequest, "bad_request", "invalid JSON: "+err.Error())
			return nil, false
		}
	}
	token, _ := req["confirm"].(string)
	delete(req, "confirm")
	if !(route.Path == "/apply" && req["when"] == "maintenance") {
		if !s.confirmed(w, r, sess, "update"+strings.ReplaceAll(route.Path, "/", "-"), token) {
			return nil, false
		}
	}
	out, err := json.Marshal(req)
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return nil, false
	}
	return out, true
}

const updatePrefix = "/api/v1/system/update"

func (s *Server) updates(w http.ResponseWriter, r *http.Request) {
	sub := strings.TrimPrefix(r.URL.Path, updatePrefix)
	route, ok, known := updproxy.Find(r.Method, sub)
	if !ok {
		if known {
			writeError(w, http.StatusMethodNotAllowed, "method_not_allowed", r.Method+" not allowed here")
		} else {
			writeError(w, http.StatusNotFound, "not_found", "no such endpoint")
		}
		return
	}
	sess, ok := s.check(w, r, true)
	if !ok {
		return
	}
	if s.Updates == nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "update agent not configured")
		return
	}
	var body *bytes.Reader
	later := false // in the maintenance window, not now
	if route.Method == http.MethodPost || route.Method == http.MethodPut {
		if ct := r.Header.Get("Content-Type"); ct != "" && !strings.HasPrefix(ct, "application/json") {
			writeError(w, http.StatusUnsupportedMediaType, "bad_request", "send application/json")
			return
		}
		buf := new(bytes.Buffer)
		if _, err := buf.ReadFrom(http.MaxBytesReader(w, r.Body, maxJSON)); err != nil {
			writeError(w, http.StatusBadRequest, "bad_request", "body too large")
			return
		}
		raw, ok := s.confirmUpdate(w, r, sess, route, buf.Bytes())
		if !ok {
			return
		}
		body = bytes.NewReader(raw)
		var q struct {
			When string `json:"when"`
		}
		later = json.Unmarshal(raw, &q) == nil && q.When == "maintenance"
	}
	var resp *updproxy.Response
	var err error
	if body != nil {
		resp, err = s.Updates.Do(r.Context(), route, body)
	} else {
		resp, err = s.Updates.Do(r.Context(), route, nil)
	}
	if route.Admin {
		status := 0
		if resp != nil {
			status = resp.Status
		}
		s.audit(r, sess, "update "+route.Method+" "+route.Upstream, err, "status", status)
	}
	if route.Admin {
		s.followUpdate(sess, route, later, resp, err)
	}
	if err != nil {
		writeError(w, http.StatusBadGateway, "update_agent_unavailable", err.Error())
		return
	}
	w.Header().Set("Content-Type", resp.ContentType)
	w.WriteHeader(resp.Status)
	_, _ = w.Write(resp.Body)
}
