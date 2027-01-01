// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"context"
	"crypto/rand"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/files"
)

// Files in the browser (DIST-049), for every NAS user. This daemon never
// touches them: each request goes to a helper that becomes the person whose
// log-in ticket it carries.

var fileStatus = map[string]int{
	"unauthorized": http.StatusUnauthorized, "not_found": http.StatusNotFound, "gone": http.StatusNotFound, "read_only": http.StatusForbidden,
	"denied": http.StatusForbidden, "bad_name": http.StatusUnprocessableEntity, "no_room": http.StatusInsufficientStorage,
	"busy": http.StatusConflict, "inside": http.StatusConflict, "offset": http.StatusConflict, "exists": http.StatusConflict,
}

func fileError(err error) (code string, status int, have int64) {
	var no *files.Refused
	if errors.As(err, &no) {
		code = no.Reply.Error
		return code, cmp.Or(fileStatus[code], http.StatusInternalServerError), no.Reply.Have
	}
	return "unavailable", http.StatusServiceUnavailable, 0
}

func (s *Server) filesFailed(w http.ResponseWriter, err error) {
	code, status, have := fileError(err)
	if status >= 500 && code != "no_room" {
		s.log().Error("files", "err", err)
	}
	if code == "offset" {
		writeJSON(w, status, map[string]any{"error": code, "message": "go on from have", "have": have})
		return
	}
	writeError(w, status, code, "files: "+code)
}

func (s *Server) ask1(w http.ResponseWriter, r *http.Request, sess *auth.Session, req files.Request) (files.Reply, bool) {
	rep, body, err := s.fileReply(r.Context(), sess, req)
	if err != nil {
		s.filesFailed(w, err)
		return rep, false
	}
	body.Close()
	return rep, true
}

func (s *Server) fileReply(ctx context.Context, sess *auth.Session, req files.Request) (files.Reply, io.ReadCloser, error) {
	if s.Files == nil {
		return files.Reply{}, nil, files.ErrUnavailable
	}
	req.Ticket = sess.Ticket
	return s.Files.Ask(ctx, req, nil, nil)
}

func (s *Server) filePlaces(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if rep, ok := s.ask1(w, r, sess, files.Request{Op: files.OpPlaces}); ok {
		writeJSON(w, http.StatusOK, map[string]any{"places": rep.Places})
	}
}

func (s *Server) fileList(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	q := r.URL.Query()
	if rep, ok := s.ask1(w, r, sess, files.Request{Op: files.OpList, Place: r.PathValue("place"), Path: q.Get("path"), Trash: q.Get("trash") == "1"}); ok {
		if rep.Entries == nil {
			rep.Entries = []files.Entry{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"entries": rep.Entries, "more": rep.More})
	}
}

func (s *Server) fileVersions(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if rep, ok := s.ask1(w, r, sess, files.Request{Op: files.OpVersions, Place: r.PathValue("place"), Path: r.URL.Query().Get("path")}); ok {
		if rep.Versions == nil {
			rep.Versions = []files.Version{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"versions": rep.Versions})
	}
}

func (s *Server) fileFolder(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Path string `json:"path"`
		Name string `json:"name"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if _, ok := s.ask1(w, r, sess, files.Request{Op: files.OpMkdir, Place: r.PathValue("place"), Path: req.Path, Name: req.Name}); ok {
		w.WriteHeader(http.StatusCreated)
	}
}

// --- work with many files --------------------------------------------------

// maxPaths of one request.
const maxPaths = 5000

// FileTask is a work that goes on when the page is closed.
type FileTask struct {
	ID   string `json:"id"`
	Op   string `json:"op"`
	To   string `json:"to,omitempty"`
	Dir  string `json:"dir,omitempty"`
	Path string `json:"path"` // the one in work
	// Number of Count, and bytes of it.
	Number   int             `json:"number"`
	Count    int             `json:"count"`
	Progress *files.Progress `json:"progress,omitempty"`
	Failed   []FileFailure   `json:"failed"`
	Ended    *time.Time      `json:"ended,omitempty"`

	user   string
	cancel context.CancelFunc
}

// FileFailure of one path.
type FileFailure struct {
	Path  string `json:"path"`
	Error string `json:"error"`
}

// fileTasks of all people, in memory: a work that was cut off by a restart
// leaves everything where it was.
type fileTasks struct {
	mu   sync.Mutex
	list []*FileTask
}

const (
	maxFileTasks = 8 // of one person at a time
	taskAge      = 10 * time.Minute
)

func (t *fileTasks) of(user string) []FileTask {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.list = slices.DeleteFunc(t.list, func(x *FileTask) bool { return x.Ended != nil && time.Since(*x.Ended) > taskAge })
	out := []FileTask{}
	for _, x := range t.list {
		if x.user == user {
			c := *x
			c.Failed = slices.Clone(x.Failed)
			out = append(out, c)
		}
	}
	return out
}

func (t *fileTasks) add(x *FileTask) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	n := 0
	for _, o := range t.list {
		if o.user == x.user && o.Ended == nil {
			n++
		}
	}
	if n >= maxFileTasks {
		return false
	}
	t.list = append(t.list, x)
	return true
}

func (t *fileTasks) set(f func()) { t.mu.Lock(); defer t.mu.Unlock(); f() }

func (s *Server) fileTaskList(w http.ResponseWriter, _ *http.Request, sess *auth.Session) {
	writeJSON(w, http.StatusOK, map[string]any{"tasks": s.fileWork.of(sess.User)})
}

func (s *Server) fileTaskStop(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	id := r.PathValue("id")
	found := false
	s.fileWork.set(func() {
		for _, x := range s.fileWork.list {
			if x.ID == id && x.user == sess.User {
				found = true
				x.cancel()
			}
		}
	})
	if !found {
		writeError(w, http.StatusNotFound, "not_found", "no such work")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// fileAction does one thing with many paths. It answers at once when that is
// quick, or with a task to look at.
func (s *Server) fileAction(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Paths   []string `json:"paths"`
		To      string   `json:"to"`
		Dir     string   `json:"dir"`
		Name    string   `json:"name"`
		Copy    bool     `json:"copy"`
		Taken   string   `json:"taken"`
		Version string   `json:"version"`
	}
	if !readLongJSON(w, r, &req, 4<<20) {
		return
	}
	op := map[string]string{"delete": files.OpDelete, "restore": files.OpRestore, "erase": files.OpErase, "move": files.OpMove, "revert": files.OpRevert}[r.PathValue("action")]
	switch {
	case op == "":
		writeError(w, http.StatusNotFound, "not_found", "no such action")
		return
	case len(req.Paths) == 0 || len(req.Paths) > maxPaths || (op == files.OpMove && req.To == "") || req.Name != "" && len(req.Paths) != 1 ||
		!slices.Contains([]string{files.Ask, files.Keep, files.Replace}, req.Taken):
		writeError(w, http.StatusBadRequest, "bad_request", "paths missing, or too many")
		return
	}
	if s.Files == nil {
		s.filesFailed(w, files.ErrUnavailable)
		return
	}
	ctx, cancel := context.WithCancel(context.WithoutCancel(r.Context()))
	t := &FileTask{ID: strings.ToLower(rand.Text()), Op: op, To: req.To, Dir: req.Dir, Count: len(req.Paths), Failed: []FileFailure{}, user: sess.User, cancel: cancel}
	if !s.fileWork.add(t) {
		cancel()
		writeError(w, http.StatusTooManyRequests, "busy", "wait for the other work")
		return
	}
	ticket, place := sess.Ticket, r.PathValue("place")
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		defer cancel()
		for i, p := range req.Paths {
			s.fileWork.set(func() { t.Path, t.Number, t.Progress = p, i+1, nil })
			_, body, err := s.Files.Ask(ctx, files.Request{Ticket: ticket, Op: op, Place: place, Path: p, To: req.To, Dir: req.Dir, Name: req.Name, Copy: req.Copy, Taken: req.Taken, Version: req.Version}, nil,
				func(at files.Progress) { s.fileWork.set(func() { t.Progress = &at }) })
			if err == nil {
				body.Close()
				continue
			}
			code, status, _ := fileError(err)
			if ctx.Err() != nil {
				code = "stopped"
			} else if status >= 500 && code != "no_room" {
				s.log().Error("files", "op", op, "err", err)
			}
			s.fileWork.set(func() { t.Failed = append(t.Failed, FileFailure{p, code}) })
			if ctx.Err() != nil {
				break
			}
		}
		now := time.Now()
		s.fileWork.set(func() { t.Ended, t.Progress = &now, nil })
	}()
	select {
	case <-ended:
	case <-time.After(700 * time.Millisecond):
	}
	for _, x := range s.fileWork.of(sess.User) {
		if x.ID == t.ID {
			status := http.StatusAccepted
			if x.Ended != nil {
				status = http.StatusOK
				s.fileWork.set(func() { // it was told
					s.fileWork.list = slices.DeleteFunc(s.fileWork.list, func(o *FileTask) bool { return o == t })
				})
			}
			writeJSON(w, status, x)
			return
		}
	}
}

// --- bytes -----------------------------------------------------------------

// patient moves the deadlines of a long transfer on while bytes flow.
type patient struct {
	c    *http.ResponseController
	last time.Time
}

const patience = 2 * time.Minute

func (p *patient) more() {
	if time.Since(p.last) > patience/8 {
		p.last = time.Now()
		_ = p.c.SetReadDeadline(p.last.Add(patience))
		_ = p.c.SetWriteDeadline(p.last.Add(patience))
	}
}

type patientReader struct {
	io.Reader
	p *patient
}

func (r patientReader) Read(b []byte) (int, error) { r.p.more(); return r.Reader.Read(b) }

// What a browser may show by itself. Anything else, above all HTML and SVG,
// would run in the page of the administrator: it is only ever saved.
var shown = map[string]string{
	".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".gif": "image/gif", ".webp": "image/webp", ".avif": "image/avif", ".bmp": "image/bmp",
	".mp4": "video/mp4", ".m4v": "video/mp4", ".webm": "video/webm", ".mov": "video/quicktime", ".mkv": "video/x-matroska",
	".mp3": "audio/mpeg", ".m4a": "audio/mp4", ".aac": "audio/aac", ".ogg": "audio/ogg", ".opus": "audio/ogg", ".flac": "audio/flac", ".wav": "audio/wav",
	".txt": "text/plain; charset=utf-8", ".log": "text/plain; charset=utf-8", ".md": "text/plain; charset=utf-8", ".srt": "text/plain; charset=utf-8", ".vtt": "text/plain; charset=utf-8",
	".nfo": "text/plain; charset=utf-8", ".json": "text/plain; charset=utf-8", ".csv": "text/plain; charset=utf-8", ".yaml": "text/plain; charset=utf-8", ".yml": "text/plain; charset=utf-8",
}

func attachment(name string) string {
	return "attachment; filename*=UTF-8''" + strings.ReplaceAll(url.QueryEscape(name), "+", "%20")
}

// fileGet sends a file, or a part of it.
func (s *Server) fileGet(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	q := r.URL.Query()
	req := files.Request{Op: files.OpStat, Place: r.PathValue("place"), Path: q.Get("path"), Version: q.Get("version")}
	rep, ok := s.ask1(w, r, sess, req)
	if !ok {
		return
	}
	if rep.Entry == nil {
		s.filesFailed(w, files.ErrUnavailable)
		return
	}
	name := path.Base(req.Path)
	h := w.Header()
	kind, show := shown[strings.ToLower(path.Ext(name))]
	if !show || q.Get("download") == "1" {
		kind = cmp.Or(kind, "application/octet-stream")
		h.Set("Content-Disposition", attachment(name))
	}
	h.Set("Content-Type", kind)
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Content-Security-Policy", "sandbox; default-src 'none'; img-src 'self'; media-src 'self'; style-src 'unsafe-inline'")
	h.Set("Cross-Origin-Resource-Policy", "same-origin")
	h.Set("Cache-Control", "private, no-cache")
	h.Set("ETag", `"`+strconv.FormatInt(rep.Entry.Time.UnixNano(), 36)+"-"+strconv.FormatInt(rep.Entry.Size, 36)+`"`)
	p := &patient{c: http.NewResponseController(w)}
	p.more()
	req.Op = files.OpRead
	f := &remote{s: s, ctx: r.Context(), sess: sess, req: req, size: rep.Entry.Size, p: p}
	defer f.Close()
	http.ServeContent(w, r, name, rep.Entry.Time, f)
}

// remote is a file behind the helper, for http.ServeContent.
type remote struct {
	s    *Server
	ctx  context.Context
	sess *auth.Session
	req  files.Request
	size int64
	at   int64
	body io.ReadCloser
	p    *patient
}

func (f *remote) Close() {
	if f.body != nil {
		f.body.Close()
		f.body = nil
	}
}

func (f *remote) Seek(offset int64, whence int) (int64, error) {
	switch whence {
	case io.SeekCurrent:
		offset += f.at
	case io.SeekEnd:
		offset += f.size
	}
	if offset < 0 {
		return 0, errors.New("before the beginning")
	}
	if offset != f.at {
		f.Close()
		f.at = offset
	}
	return offset, nil
}

func (f *remote) Read(b []byte) (int, error) {
	if f.at >= f.size {
		return 0, io.EOF
	}
	if f.body == nil {
		f.req.Offset = f.at
		_, body, err := f.s.fileReply(f.ctx, f.sess, f.req)
		if err != nil {
			return 0, err
		}
		f.body = body
	}
	f.p.more()
	n, err := f.body.Read(b)
	f.at += int64(n)
	return n, err
}

// fileZip sends many files and folders as one archive.
func (s *Server) fileZip(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	q := r.URL.Query()
	req := files.Request{Op: files.OpZip, Place: r.PathValue("place"), Path: q.Get("path"), Names: q["name"]}
	if len(req.Names) == 0 || len(req.Names) > maxPaths {
		writeError(w, http.StatusBadRequest, "bad_request", "name missing")
		return
	}
	_, body, err := s.fileReply(r.Context(), sess, req)
	if err != nil {
		s.filesFailed(w, err)
		return
	}
	defer body.Close()
	name := strings.Trim(path.Base(req.Path), "/.")
	if len(req.Names) == 1 {
		name = req.Names[0]
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", attachment(cmp.Or(name, "files")+".zip"))
	w.Header().Set("Cache-Control", "no-store")
	p := &patient{c: http.NewResponseController(w)}
	if _, err := io.Copy(w, patientReader{body, p}); err != nil {
		panic(http.ErrAbortHandler) // the browser sees that it is not whole
	}
}

func upload(r *http.Request) (files.Request, bool) {
	q := r.URL.Query()
	size, err := strconv.ParseInt(q.Get("size"), 10, 64)
	ms, err2 := strconv.ParseInt(cmp.Or(q.Get("time"), "0"), 10, 64)
	req := files.Request{Place: r.PathValue("place"), Path: q.Get("path"), Size: size, Taken: q.Get("taken")}
	if ms != 0 {
		req.Time = time.UnixMilli(ms)
	}
	return req, err == nil && err2 == nil && size >= 0 && req.Path != "" && slices.Contains([]string{files.Ask, files.Keep, files.Replace}, req.Taken)
}

// fileUpload takes a file in parts. GET: how much of it is here; PUT with
// offset: the next bytes; DELETE: forget it.
func (s *Server) fileUpload(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	req, ok := upload(r)
	if !ok {
		writeError(w, http.StatusBadRequest, "bad_request", "path, size and time (ms) missing")
		return
	}
	var body io.Reader
	switch r.Method {
	case http.MethodPut:
		var err error
		req.Op = files.OpPut
		req.Offset, err = strconv.ParseInt(r.URL.Query().Get("offset"), 10, 64)
		if err != nil || r.ContentLength < 0 || req.Offset < 0 || req.Offset+r.ContentLength > req.Size {
			writeError(w, http.StatusBadRequest, "bad_request", "offset and Content-Length missing")
			return
		}
		req.Length = r.ContentLength
		p := &patient{c: http.NewResponseController(w)}
		p.more()
		body = patientReader{r.Body, p}
	case http.MethodDelete:
		req.Op = files.OpForget
	default:
		req.Op = files.OpHave
	}
	if s.Files == nil {
		s.filesFailed(w, files.ErrUnavailable)
		return
	}
	req.Ticket = sess.Ticket
	rep, out, err := s.Files.Ask(r.Context(), req, body, nil)
	if err != nil {
		s.filesFailed(w, err)
		return
	}
	out.Close()
	if req.Op == files.OpForget {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"have": rep.Have, "done": rep.Done, "path": rep.Path})
}
