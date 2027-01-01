// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http"
	"os/user"
	"strconv"

	"github.com/DenisHumen/kinolune/distro/admin/internal/apps"
	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Apps in containers (DIST-050). The catalog and Compose files are read here,
// without rights; the helper checks the result again and runs it.

func (s *Server) apps(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.ask(w, r, sess, s.Apps, privhelper.Request{Op: privhelper.OpApps}, false); ok {
		if resp.Apps == nil {
			resp.Apps = &privhelper.AppState{Apps: []apps.View{}, Left: []apps.Left{}}
		}
		writeJSON(w, http.StatusOK, resp.Apps)
	}
}

func (s *Server) appCatalog(w http.ResponseWriter, _ *http.Request, _ *auth.Session) {
	all, err := apps.Catalog()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "system", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"apps": all, "categories": apps.Categories})
}

// readCompose tells what a file says and what will not do, before anything is
// installed.
const maxCompose = 400 << 10 // a file of 128 KB with its quotes escaped, and the values

func (s *Server) readCompose(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	var req struct {
		Text   string            `json:"text"`
		Values map[string]string `json:"values"`
	}
	if !readLongJSON(w, r, &req, maxCompose) {
		return
	}
	c, err := apps.ParseCompose([]byte(req.Text), req.Values)
	if err != nil {
		writeError(w, http.StatusBadRequest, "not_compose", err.Error())
		return
	}
	c.Problems = append(c.Problems, c.Advice(apps.FolderRoots{Media: samba.MediaDir, Pools: samba.PoolsDir})...)
	if c.Problems == nil {
		c.Problems = []apps.Problem{}
	}
	writeJSON(w, http.StatusOK, c)
}

// writeCompose puts what was changed in the form into the text, and leaves
// every other line of it as it is (DIST-054).
func (s *Server) writeCompose(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	var req struct {
		App  apps.App `json:"app"`
		Text string   `json:"text"`
	}
	if !readLongJSON(w, r, &req, 2*maxCompose) {
		return
	}
	out, whole := apps.WriteCompose([]byte(req.Text), req.App)
	writeJSON(w, http.StatusOK, map[string]any{"text": string(out), "whole": whole})
}

// appCompose is an installed app as a Compose file.
func (s *Server) appCompose(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := appID(w, r)
	if !ok {
		return
	}
	resp, ok := s.ask(w, r, sess, s.Apps, privhelper.Request{Op: privhelper.OpApp, App: &privhelper.AppRequest{ID: id}}, false)
	if !ok || resp.App == nil {
		return
	}
	out, whole := apps.WriteCompose([]byte(resp.App.Source), *resp.App)
	writeJSON(w, http.StatusOK, map[string]any{"app": resp.App, "text": string(out), "whole": whole})
}

// people is the group of those who use the shares.
func people() int {
	g, err := user.LookupGroup("alpha-users")
	if err != nil {
		return 0
	}
	n, _ := strconv.Atoi(g.Gid)
	return n
}

func (s *Server) appProblems(w http.ResponseWriter, list []apps.Problem) {
	writeJSON(w, http.StatusUnprocessableEntity, map[string]any{"error": "problems", "message": list[0].Error(), "problems": list})
}

// installApp from the catalog, from a record (a person's own, made of a
// Compose file), or again from the data on a pool.
func (s *Server) installApp(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Catalog string            `json:"catalog"`
		Title   string            `json:"title"`
		Pool    string            `json:"pool"`
		Folders map[string]string `json:"folders"`
		Port    int               `json:"port"`
		Memory  int64             `json:"memory"`
		App     *apps.App         `json:"app"`
		Left    string            `json:"left"`
	}
	if !readLongJSON(w, r, &req, maxCompose) {
		return
	}
	q := privhelper.AppRequest{Pool: req.Pool}
	op := privhelper.OpAppInstall
	switch {
	case req.Left != "":
		op, q.ID = privhelper.OpAppAdopt, req.Left
	case req.Catalog != "":
		e, err := apps.Find(req.Catalog)
		if err != nil {
			writeError(w, http.StatusNotFound, "not_found", "no such app in the catalog")
			return
		}
		c, err := e.Make(req.Folders, people())
		if err != nil {
			writeError(w, http.StatusInternalServerError, "system", err.Error())
			return
		}
		if len(c.Problems) > 0 {
			s.appProblems(w, c.Problems)
			return
		}
		q.App = &c.App
		q.App.Choose(req.Port, req.Memory)
		if req.Title != "" {
			q.App.Title = req.Title
		}
	case req.App != nil:
		q.App = req.App
		q.App.Catalog, q.App.Source = "", req.App.Masked(req.App.Source)
		if req.Title != "" {
			q.App.Title = req.Title
		}
	default:
		writeError(w, http.StatusBadRequest, "bad_request", "app missing")
		return
	}
	if q.App != nil {
		q.App.Pool = req.Pool
	}
	s.appDo(w, r, sess, privhelper.Request{Op: op, App: &q}, http.StatusAccepted)
}

func (s *Server) appDo(w http.ResponseWriter, r *http.Request, sess *auth.Session, req privhelper.Request, status int) {
	resp, ok := s.ask(w, r, sess, s.Apps, req, req.ActorPassword != "")
	switch {
	case !ok:
	case len(resp.Problems) > 0:
		s.appProblems(w, resp.Problems)
	default:
		writeJSON(w, status, resp.App)
	}
}

func appID(w http.ResponseWriter, r *http.Request) (string, bool) {
	id := r.PathValue("id")
	if !apps.ValidID(id) {
		writeError(w, http.StatusNotFound, "not_found", "no such app")
		return "", false
	}
	return id, true
}

func (s *Server) setApp(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := appID(w, r)
	var req struct {
		apps.App
		// For a change that could show the passwords of the app.
		AdminPassword string `json:"admin_password"`
	}
	if !ok || !readLongJSON(w, r, &req, maxCompose) {
		return
	}
	req.Source = req.Masked(req.Source)
	q := privhelper.Request{Op: privhelper.OpAppSet, App: &privhelper.AppRequest{ID: id, App: &req.App}, ActorPassword: req.AdminPassword}
	s.appDo(w, r, sess, q, http.StatusAccepted)
}

func (s *Server) appAction(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := appID(w, r)
	var req struct {
		Pool          string `json:"pool"`
		On            bool   `json:"on"`
		AdminPassword string `json:"admin_password"`
	}
	if !ok || !readJSON(w, r, &req) {
		return
	}
	q := privhelper.Request{App: &privhelper.AppRequest{ID: id}}
	switch r.PathValue("action") {
	case "start":
		q.Op, q.App.On = privhelper.OpAppPower, true
	case "stop":
		q.Op = privhelper.OpAppPower
	case "autostart":
		q.Op, q.App.On = privhelper.OpAppAutostart, req.On
	case "update":
		q.Op = privhelper.OpAppUpdate
	case "undo":
		q.Op = privhelper.OpAppUndo
	case "cancel":
		q.Op = privhelper.OpAppCancel
	case "move":
		q.Op, q.App.Pool = privhelper.OpAppMove, req.Pool
	case "secrets":
		q.Op, q.ActorPassword = privhelper.OpAppSecrets, req.AdminPassword
		if resp, ok := s.ask(w, r, sess, s.Apps, q, true); ok {
			writeJSON(w, http.StatusOK, map[string]any{"secrets": resp.Secrets})
		}
		return
	default:
		writeError(w, http.StatusNotFound, "not_found", "no such action")
		return
	}
	s.appDo(w, r, sess, q, http.StatusAccepted)
}

// removeApp: the data stays on the pool unless erase_data is set, which needs
// the administrator's password.
func (s *Server) removeApp(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := appID(w, r)
	var req struct {
		EraseData     bool   `json:"erase_data"`
		AdminPassword string `json:"admin_password"`
	}
	if !ok || !readJSON(w, r, &req) {
		return
	}
	q := privhelper.Request{Op: privhelper.OpAppRemove, App: &privhelper.AppRequest{ID: id}, Erase: req.EraseData, ActorPassword: req.AdminPassword}
	if _, ok := s.ask(w, r, sess, s.Apps, q, req.EraseData); ok {
		w.WriteHeader(http.StatusAccepted)
	}
}

func (s *Server) appLog(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id, ok := appID(w, r)
	if !ok {
		return
	}
	n, err := strconv.Atoi(r.URL.Query().Get("lines"))
	if err != nil {
		n = 200
	}
	q := privhelper.Request{Op: privhelper.OpAppLogs, App: &privhelper.AppRequest{ID: id, Service: r.URL.Query().Get("service"), Lines: n}}
	if resp, ok := s.ask(w, r, sess, s.Apps, q, false); ok {
		if resp.Log == nil {
			resp.Log = []apps.Line{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"lines": resp.Log})
	}
}
