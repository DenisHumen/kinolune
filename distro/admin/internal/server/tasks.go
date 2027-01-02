// SPDX-License-Identifier: MPL-2.0

package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/updproxy"
)

// The history of tasks (DIST-066). Every change through the API is one,
// without its handler knowing: see taskOf. What takes hours is done by a job
// of the root helper, which writes its own task; here only the name of who
// asked is left for it.

type taskRule struct {
	kind string
	// object: a value of the path ("{name}") or of the body ("title").
	object string
	// job: the key under which the job of the helper looks for who asked;
	// "{id}" is filled in from the path.
	job string
}

// taskOf a route, or of one action of a route ("… {action} update"). A changing route that is not here is no task: look at
// noTask, a test demands that each is in one of the two.
var taskOf = map[string]taskRule{
	"POST /api/v1/services/{unit}/restart":             {kind: "service_restart", object: "{unit}"},
	"POST /api/v1/network/connections/{uuid}/up":       {kind: "net_up"},
	"POST /api/v1/network/connections/{uuid}/down":     {kind: "net_down"},
	"PUT /api/v1/network/wireless":                     {kind: "wireless"},
	"PUT /api/v1/network/connections/{uuid}/address":   {kind: "net_address"},
	"DELETE /api/v1/network/address-change":            {kind: "net_address_back"},
	"POST /api/v1/network/wifi/connect":                {kind: "wifi_connect"},
	"DELETE /api/v1/network/wifi/saved/{uuid}":         {kind: "wifi_forget"},
	"PUT /api/v1/firewall/openings/{name}":             {kind: "firewall", object: "{name}"},
	"POST /api/v1/users":                               {kind: "user_create", object: "username"},
	"PUT /api/v1/users/{name}/password":                {kind: "user_password", object: "{name}"},
	"PUT /api/v1/users/{name}/admin":                   {kind: "user_admin", object: "{name}"},
	"DELETE /api/v1/users/{name}":                      {kind: "user_delete", object: "{name}"},
	"PUT /api/v1/users/{name}/folders":                 {kind: "user_folders", object: "{name}"},
	"POST /api/v1/users/{name}/sign-out":               {kind: "user_sign_out", object: "{name}"},
	"PUT /api/v1/sharing":                              {kind: "sharing"},
	"POST /api/v1/sharing/folders":                     {kind: "folder_create", object: "name"},
	"PUT /api/v1/sharing/folders/{id}":                 {kind: "folder_change", object: "name"},
	"POST /api/v1/sharing/folders/{id}/move":           {kind: "folder_move", object: "{id}", job: "move-folder/{id}"},
	"DELETE /api/v1/sharing/folders/{id}":              {kind: "folder_delete", object: "{id}"},
	"PUT /api/v1/ssh":                                  {kind: "ssh"},
	"POST /api/v1/ssh/keys":                            {kind: "ssh_key_add", object: "user"},
	"DELETE /api/v1/ssh/keys":                          {kind: "ssh_key_remove", object: "user"},
	"POST /api/v1/disks/{device}/mount":                {kind: "disk_mount", object: "{device}"},
	"POST /api/v1/disks/{device}/unmount":              {kind: "disk_unmount", object: "{device}"},
	"PUT /api/v1/disks/bays":                           {kind: "disk_bays"},
	"POST /api/v1/disks/{device}/check":                {kind: "disk_check", object: "{device}", job: "disk/{device}"},
	"PUT /api/v1/disks/{device}/spare":                 {kind: "disk_spare", object: "{device}"},
	"POST /api/v1/disks/{device}/erase":                {kind: "disk_erase", object: "{device}"},
	"POST /api/v1/disks/{device}/overwrite":            {kind: "disk_erase", object: "{device}", job: "disk/{device}"},
	"POST /api/v1/storage/pools":                       {kind: "pool_create", object: "name"},
	"POST /api/v1/storage/pools/{name}/replace":        {kind: "pool_replace", object: "{name}"},
	"PUT /api/v1/storage/pools/{name}":                 {kind: "pool_rename", object: "title"},
	"DELETE /api/v1/storage/pools/{name}":              {kind: "pool_erase", object: "{name}"},
	"POST /api/v1/storage/pools/{name}/change":         {kind: "pool_change", object: "{name}", job: "change-pool/{name}"},
	"POST /api/v1/storage/pools/{name}/change/cancel":  {kind: "pool_change_cancel", object: "{name}", job: "change-pool/{name}"},
	"POST /api/v1/storage/pools/{name}/change/retry":   {kind: "pool_change", object: "{name}", job: "change-pool/{name}"},
	"POST /api/v1/storage/pools/{name}/detach":         {kind: "pool_detach", object: "{name}"},
	"POST /api/v1/storage/pools/{name}/recovery-key":   {kind: "pool_key", object: "{name}"},
	"POST /api/v1/storage/attach":                      {kind: "pool_attach", object: "name"},
	"POST /api/v1/storage/archives/attach":             {kind: "pool_attach", object: "name"},
	"PUT /api/v1/storage/archives/{name}":              {kind: "pool_rename", object: "title"},
	"DELETE /api/v1/storage/archives/{name}":           {kind: "pool_erase", object: "{name}"},
	"POST /api/v1/storage/archives/{name}/add":         {kind: "archive_add", object: "{name}", job: "archive/{name}"},
	"POST /api/v1/storage/archives/{name}/replace":     {kind: "pool_replace", object: "{name}", job: "archive/{name}"},
	"POST /api/v1/storage/archives/{name}/sync":        {kind: "archive_sync", object: "{name}", job: "archive/{name}"},
	"POST /api/v1/storage/archives/{name}/detach":      {kind: "pool_detach", object: "{name}"},
	"POST /api/v1/snapshots":                           {kind: "snapshot_create", object: "pool"},
	"PUT /api/v1/snapshots/{pool}/{subvolume}/policy":  {kind: "snapshot_policy", object: "{pool}"},
	"DELETE /api/v1/snapshots/{pool}/{subvolume}/{id}": {kind: "snapshot_delete", object: "{pool}"},
	"POST /api/v1/restore/file":                        {kind: "restore_file", object: "pool"},
	"POST /api/v1/restore/subvolume":                   {kind: "restore_folder", object: "pool"},
	"POST /api/v1/restore/backup":                      {kind: "restore", job: "restore"},
	"POST /api/v1/backups":                             {kind: "backup_create", object: "name"},
	"POST /api/v1/backups/connect":                     {kind: "backup_create", object: "name"},
	"POST /api/v1/backups/disks/format":                {kind: "backup_format"},
	"PUT /api/v1/backups/{id}":                         {kind: "backup_change", object: "{id}"},
	"DELETE /api/v1/backups/{id}":                      {kind: "backup_delete", object: "{id}"},
	"POST /api/v1/backups/{id}/run":                    {kind: "backup", object: "{id}", job: "backup/{id}"},
	"POST /api/v1/backups/{id}/recovery-key":           {kind: "backup_key", object: "{id}"},
	"POST /api/v1/library-move":                        {kind: "library_move", job: "library"},
	"POST /api/v1/apps":                                {kind: "app_install", job: "app-new"},
	"PUT /api/v1/apps/{id}":                            {kind: "app_change", object: "{id}", job: "app/{id}"},
	"DELETE /api/v1/apps/{id}":                         {kind: "app_remove", object: "{id}", job: "app/{id}"},
	"POST /api/v1/apps/{id}/{action} start":            {kind: "app_start", object: "{id}"},
	"POST /api/v1/apps/{id}/{action} stop":             {kind: "app_stop", object: "{id}"},
	"POST /api/v1/apps/{id}/{action} autostart":        {kind: "app_autostart", object: "{id}"},
	"POST /api/v1/apps/{id}/{action} update":           {kind: "app_update", object: "{id}", job: "app/{id}"},
	"POST /api/v1/apps/{id}/{action} undo":             {kind: "app_undo", object: "{id}", job: "app/{id}"},
	"POST /api/v1/apps/{id}/{action} move":             {kind: "app_move", object: "{id}", job: "app/{id}"},
	"PUT /api/v1/machine":                              {kind: "machine"},
	"POST /api/v1/settings-file/restore":               {kind: "settings_restore"},
	"POST /api/v1/reset":                               {kind: "reset"},
	"PUT /api/v1/notify":                               {kind: "notify"},
	"PUT /api/v1/ups":                                  {kind: "ups"},
	"POST /api/v1/power/{action}":                      {kind: "power", object: "{action}"},
}

// noTask: these change nothing a person would look for later.
var noTask = []string{
	"POST /api/v1/backups/host",                      // only looks at another NAS
	"POST /api/v1/session", "DELETE /api/v1/session", // the log of the service has them
	"POST /api/v1/network/address-change/confirm",                                  // belongs to net_address
	"POST /api/v1/network/wifi/trial/confirm", "DELETE /api/v1/network/wifi/trial", // belong to wifi_connect
	"POST /api/v1/network/wifi/scan", "POST /api/v1/network/check", // change nothing
	"DELETE /api/v1/sessions", "DELETE /api/v1/sessions/{id}", // so are these
	"POST /api/v1/notices/{id}/read",
	"DELETE /api/v1/library-move", // the task itself says so
	// Files of people are theirs: other administrators do not read here what
	// somebody uploads or deletes. Long copies have their own list (DIST-049).
	"PUT /api/v1/files/{place}/upload", "DELETE /api/v1/files/{place}/upload", "POST /api/v1/files/{place}/folder",
	"POST /api/v1/files/{place}/do/{action}", "DELETE /api/v1/file-tasks/{id}",
	"POST /api/v1/notify/test",
	"POST /api/v1/library-films",                                          // a part of a new storage and of the first steps
	"PUT /api/v1/first-steps",                                             // only what this page shows
	"PUT /api/v1/disks/{device}/lamp",                                     // a minute of light
	"POST /api/v1/storage/plan", "POST /api/v1/storage/pools/{name}/plan", // only asks
	"POST /api/v1/snapshots/{pool}/resume",
	"POST /api/v1/backups/disks/scan", // only looks
	"POST /api/v1/backups/{id}/confirm",
	"POST /api/v1/apps/compose", "POST /api/v1/apps/compose/text", // only read a file
	"POST /api/v1/apps/{id}/{action}",                                // the other actions: cancel is told by the task itself
	"POST /api/v1/backups/{id}/stop", "POST /api/v1/tasks/{id}/stop", // the task itself says so
}

// quick: what ends sooner is written once, when it ends; what is refused at
// once (a wrong password, a name that is taken) was never begun.
const quick = time.Second

// asTask does h and writes it into the history.
func (s *Server) asTask(w http.ResponseWriter, r *http.Request, sess *auth.Session, h func(http.ResponseWriter)) {
	rule, ok := taskOf[r.Pattern]
	if !ok {
		rule, ok = taskOf[r.Pattern+" "+r.PathValue("action")]
	}
	if !ok || s.Tasks == nil {
		h(w)
		return
	}
	job := rule.job
	if before, rest, ok := strings.Cut(job, "{"); ok {
		job = before + r.PathValue(strings.TrimSuffix(rest, "}"))
	}
	if job != "" {
		if err := s.Tasks.Ask(job, sess.User); err != nil {
			s.log().Warn("task history", "err", err)
		}
	}
	s.runTask(w, tasks.Task{Kind: rule.kind, Object: s.taskObject(w, r, rule.object), User: sess.User, Start: s.now().UTC().Truncate(time.Second)}, job, h)
}

func (s *Server) runTask(w http.ResponseWriter, t tasks.Task, job string, h func(http.ResponseWriter)) {
	begun := make(chan *tasks.Active, 1)
	timer := time.AfterFunc(quick, func() {
		a, err := s.Tasks.Begin(t)
		if err != nil {
			s.log().Warn("task history", "err", err)
		}
		begun <- a
	})
	rec := &recorder{ResponseWriter: w, status: http.StatusOK}
	done := false
	defer func() {
		if !done { // a panic: net/http goes on, the history must too
			rec.status, rec.body = http.StatusInternalServerError, nil
		}
		var a *tasks.Active
		if !timer.Stop() {
			a = <-begun
		}
		state, code, why := tasks.OK, "", ""
		if rec.status >= 400 {
			state = tasks.Failed
			code, why = rec.why()
		}
		if job != "" {
			if state == tasks.OK { // the job itself is the task
				if a != nil {
					a.Drop()
				}
				return
			}
			s.Tasks.Unask(job)
		}
		if a == nil {
			if rec.status >= 400 && rec.status < 500 {
				return
			}
			var err error
			if a, err = s.Tasks.Begin(t); err != nil {
				s.log().Warn("task history", "err", err)
				return
			}
		}
		end := func() error { return a.End(state, "") }
		if state == tasks.Failed {
			end = func() error { return a.Fail(code, why) }
		}
		if err := end(); err != nil {
			s.log().Warn("task history", "err", err)
		}
	}()
	h(rec)
	done = true
}

// taskObject names what the request is about. Folders and copies have ids in
// the path: their names are those the pages were shown last.
func (s *Server) taskObject(w http.ResponseWriter, r *http.Request, object string) string {
	if object == "" {
		return ""
	}
	if name, ok := strings.CutPrefix(object, "{"); ok {
		v := r.PathValue(strings.TrimSuffix(name, "}"))
		s.mu.Lock()
		known := s.names[v]
		s.mu.Unlock()
		if name == "id}" || name == "device}" && known != "" {
			return known
		}
		return cut(v)
	}
	b, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxJSON))
	// The handler reads it again, and says what is wrong with it.
	r.Body = struct {
		io.Reader
		io.Closer
	}{io.MultiReader(bytes.NewReader(b), errReader{err}), r.Body}
	var q map[string]json.RawMessage
	var v string
	_ = json.Unmarshal(b, &q)
	_ = json.Unmarshal(q[object], &v)
	return cut(v)
}

// errReader goes on with the error the body ended with.
type errReader struct{ err error }

func (e errReader) Read([]byte) (int, error) {
	if e.err != nil {
		return 0, e.err
	}
	return 0, io.EOF
}

func cut(s string) string {
	if r := []rune(s); len(r) > 100 {
		return string(r[:100])
	}
	return s
}

// remember the names of folders and copies that a helper told.
func (s *Server) remember(resp privhelper.Response) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.names == nil {
		s.names = map[string]string{}
	}
	if resp.Settings != nil {
		for _, f := range resp.Settings.Folders {
			s.names[f.ID] = f.Name
		}
	}
	if resp.Apps != nil {
		for _, a := range resp.Apps.Apps {
			s.names[a.ID] = a.Title
		}
	}
	if resp.Backups != nil {
		for _, t := range resp.Backups.Targets {
			s.names[t.ID] = t.Name
		}
	}
}

// rememberDisk by the name that the jobs of the helper write into the history
// too (diskTitle there): what is printed on it, not sdb.
func (s *Server) rememberDisk(d system.Drive) {
	name := strings.TrimSpace(d.Model)
	if n := strings.TrimSpace(d.Serial); n != "" {
		name += " …" + n[max(0, len(n)-4):]
	}
	if name == "" || len(d.Devices) == 0 {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.names == nil {
		s.names = map[string]string{}
	}
	s.names[filepath.Base(d.Devices[0])] = name
}

// recorder sees how a request ended.
type recorder struct {
	http.ResponseWriter
	status int
	body   []byte
	wrote  bool
}

func (r *recorder) WriteHeader(status int) {
	if !r.wrote {
		r.status, r.wrote = status, true
	}
	r.ResponseWriter.WriteHeader(status)
}

func (r *recorder) Write(b []byte) (int, error) {
	r.wrote = true
	if r.status >= 400 && len(r.body) < 4096 {
		r.body = append(r.body, b[:min(len(b), 4096)]...)
	}
	return r.ResponseWriter.Write(b)
}

// Unwrap is for http.ResponseController.
func (r *recorder) Unwrap() http.ResponseWriter { return r.ResponseWriter }

// why it failed: the code of the API and the words of the program.
func (r *recorder) why() (code, text string) {
	var e apiError
	if json.Unmarshal(r.body, &e) == nil && e.Message != "" {
		return e.Error, e.Message
	}
	return e.Error, http.StatusText(r.status)
}

// --- updates: the agent does them, the history follows -----------------------------------

var updateTasks = map[string]string{"/check": "update_check", "/download": "update_download", "/apply": "update_apply", "/rollback": "update_rollback", "/settings": "update_settings"}

// updateState is what is read of the agent's status.
type updateState struct {
	Update struct {
		Operation *struct {
			Kind string `json:"kind"`
		} `json:"operation"`
		LastError *struct {
			Code    string    `json:"code"`
			Message string    `json:"message"`
			At      time.Time `json:"at"`
		} `json:"last_error"`
	} `json:"update"`
}

// followUpdate writes the task of a request to the agent that was answered
// with resp, and stays with it until the agent is ready.
func (s *Server) followUpdate(sess *auth.Session, route updproxy.Route, later bool, resp *updproxy.Response, failed error) {
	kind := updateTasks[route.Path]
	if kind == "" || s.Tasks == nil || resp != nil && resp.Status >= 400 && resp.Status < 500 {
		return
	}
	long := route.Method == http.MethodPost && !later
	switch {
	case route.Method == http.MethodDelete:
		kind = "update_cancel"
	case later:
		kind = "update_planned"
	}
	a, err := s.Tasks.Begin(tasks.Task{Kind: kind, User: sess.User, Reboot: long && (route.Path == "/apply" || route.Path == "/rollback")})
	if err != nil {
		s.log().Warn("task history", "err", err)
		return
	}
	switch {
	case failed != nil:
		_ = a.End(tasks.Failed, failed.Error())
	case resp.Status >= 400:
		_ = a.End(tasks.Failed, http.StatusText(resp.Status))
	case !long:
		_ = a.End(tasks.OK, "")
	default:
		go s.awaitUpdate(a, s.now())
	}
}

// updateEvery: how often the agent is asked how far it is.
var updateEvery = 2 * time.Second

func (s *Server) awaitUpdate(a *tasks.Active, since time.Time) {
	route, _, _ := updproxy.Find(http.MethodGet, "/status")
	silent := 0
	for end := time.Now().Add(12 * time.Hour); time.Now().Before(end); {
		time.Sleep(updateEvery)
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		resp, err := s.Updates.Do(ctx, route, nil)
		cancel()
		var st updateState
		if err == nil && resp.Status == http.StatusOK {
			err = json.Unmarshal(resp.Body, &st)
		} else if err == nil {
			err = errors.New(http.StatusText(resp.Status))
		}
		if err != nil {
			// The agent may be restarting; the server may be going down.
			if silent++; silent < 30 {
				continue
			}
			_ = a.End(tasks.Cut, "")
			return
		}
		silent = 0
		if st.Update.Operation != nil {
			continue
		}
		if e := st.Update.LastError; e != nil && !e.At.Before(since.Truncate(time.Second)) {
			_ = a.Fail(e.Code, e.Message)
			return
		}
		_ = a.End(tasks.OK, "")
		return
	}
	_ = a.End(tasks.Cut, "")
}

// --- the API -----------------------------------------------------------------------------

func (s *Server) listTasks(w http.ResponseWriter, _ *http.Request, _ *auth.Session) {
	if s.Tasks == nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "not available")
		return
	}
	l, err := s.Tasks.List()
	if err != nil {
		s.systemError(w, err)
		return
	}
	if l == nil {
		l = []tasks.Task{}
	}
	for i := range l {
		l[i].Boot, l[i].Reboot = "", false // ours
	}
	writeJSON(w, http.StatusOK, map[string]any{"tasks": l, "now": s.now().UTC()})
}

func (s *Server) stopTask(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if s.Tasks == nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "not available")
		return
	}
	t, err := s.Tasks.Stop(r.PathValue("id"))
	s.audit(r, sess, "task_stop", err, "kind", t.Kind, "object", t.Object)
	if errors.Is(err, tasks.ErrNotRunning) {
		writeError(w, http.StatusConflict, "conflict", err.Error())
		return
	}
	if err != nil {
		s.systemError(w, err)
		return
	}
	w.WriteHeader(http.StatusAccepted)
}
