// SPDX-License-Identifier: MPL-2.0

// Package fake is an admin API for the tests of the terminal interface. It
// answers with the fixtures recorded from the real server (testdata/api) and
// keeps what the program sent.
package fake

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
)

// The administrator of the fake server.
const (
	User     = "anna"
	Password = "correct horse"
)

// files are the fixtures behind the GET requests.
var files = map[string]string{
	"/info": "info", "/system": "system", "/system/history": "history", "/notices": "notices", "/storage": "storage",
	"/disks": "disks", "/services": "services", "/system/update/status": "update", "/sharing": "sharing",
	"/network": "network", "/network/connections": "connections", "/firewall": "firewall", "/ssh": "ssh", "/users": "users",
	"/power": "power",
}

// Request is a changing request the program sent.
type Request struct {
	Method, Path string
	Body         map[string]any
}

func (r Request) String() string {
	b, _ := json.Marshal(r.Body)
	return r.Method + " " + r.Path + " " + string(b)
}

// Answer is an answer of the server.
type Answer struct {
	Status int
	Body   any
	Header map[string]string
}

// Error is the answer to a refused request.
func Error(status int, code string) *Answer {
	return &Answer{Status: status, Body: map[string]any{"error": code, "message": code}}
}

// Server is the fake server.
type Server struct {
	t    testing.TB
	http *httptest.Server
	mu   sync.Mutex
	data map[string]map[string]any
	sent []Request
	on   map[string]func(Request) *Answer
	seq  int
	live map[string]string // session → CSRF token
	conf map[string]string // confirm token → path
	down bool
}

// Dir is the directory of the fixtures.
func Dir() string {
	_, file, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(file), "..", "..", "testdata", "api")
}

// New starts a fake server.
func New(t testing.TB) *Server {
	s := &Server{t: t, data: map[string]map[string]any{}, on: map[string]func(Request) *Answer{}, live: map[string]string{}, conf: map[string]string{}}
	for _, name := range append([]string{"journal", "plan"}, values(files)...) {
		b, err := os.ReadFile(filepath.Join(Dir(), name+".json"))
		if err != nil {
			t.Fatal(err)
		}
		var v map[string]any
		if err := json.Unmarshal(b, &v); err != nil {
			t.Fatal(name, err)
		}
		s.data[name] = v
	}
	s.http = httptest.NewServer(http.HandlerFunc(s.serve))
	t.Cleanup(s.http.Close)
	return s
}

func values(m map[string]string) []string {
	var out []string
	for _, v := range m {
		out = append(out, v)
	}
	return out
}

// Client is a client of this server.
func (s *Server) Client() *client.Client {
	addr := s.http.Listener.Addr().String()
	return client.NewDial(func(ctx context.Context) (net.Conn, error) {
		s.mu.Lock()
		down := s.down
		s.mu.Unlock()
		if down {
			return nil, &net.OpError{Op: "dial", Err: fmt.Errorf("refused")}
		}
		return (&net.Dialer{}).DialContext(ctx, "tcp", addr)
	})
}

// Edit changes an answer.
func (s *Server) Edit(name string, f func(d map[string]any)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	d, ok := s.data[name]
	if !ok {
		s.t.Fatal("no fixture ", name)
	}
	f(d)
}

// On answers a changing request («POST /storage/pools») itself; nil leaves it
// to the server.
func (s *Server) On(request string, f func(Request) *Answer) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.on[request] = f
}

// Down stops or starts the server.
func (s *Server) Down(down bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.down = down
	if down {
		s.http.CloseClientConnections()
	}
}

// Logout ends every session on the server.
func (s *Server) Logout() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.live = map[string]string{}
}

// Sent are the changing requests so far, log-ins and log-outs left out.
func (s *Server) Sent() []Request {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]Request(nil), s.sent...)
}

// Sessions is how many sessions are open.
func (s *Server) Sessions() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.live)
}

func (s *Server) serve(w http.ResponseWriter, r *http.Request) {
	raw, _ := io.ReadAll(r.Body)
	s.mu.Lock()
	a, own := s.answer(w, r, raw)
	s.mu.Unlock()
	if own != nil {
		if x := own(); x != nil {
			a = x
		}
	}
	for k, v := range a.Header {
		w.Header().Set(k, v)
	}
	if a.Body == nil {
		w.WriteHeader(a.Status)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(a.Status)
	_ = json.NewEncoder(w).Encode(a.Body)
}

func (s *Server) answer(w http.ResponseWriter, r *http.Request, raw []byte) (*Answer, func() *Answer) {
	path := strings.TrimPrefix(r.URL.EscapedPath(), "/api/v1")
	if path == "/info" {
		return &Answer{Status: 200, Body: s.data["info"]}, nil
	}
	req := Request{Method: r.Method, Path: path}
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &req.Body); err != nil {
			return Error(400, "bad_request"), nil
		}
	}
	if r.Method == "POST" && path == "/session" {
		if f := s.on["POST /session"]; f != nil {
			if a := f(req); a != nil {
				return a, nil
			}
		}
		if req.Body["password"] != Password {
			return Error(401, "invalid_credentials"), nil
		}
		s.seq++
		id, csrf := fmt.Sprint("s", s.seq), fmt.Sprint("c", s.seq)
		s.live[id] = csrf
		http.SetCookie(w, &http.Cookie{Name: "__Host-alpha_admin", Value: id, Path: "/", Secure: true, HttpOnly: true})
		return &Answer{Status: 200, Body: map[string]any{"user": req.Body["username"], "csrf_token": csrf}}, nil
	}
	id := ""
	if c, err := r.Cookie("__Host-alpha_admin"); err == nil {
		id = c.Value
	}
	csrf, live := s.live[id]
	if !live {
		return Error(401, "unauthorized"), nil
	}
	if r.Method == "GET" {
		if strings.HasPrefix(path, "/services/") && strings.HasSuffix(path, "/journal") {
			return &Answer{Status: 200, Body: clone(s.data["journal"])}, nil
		}
		if a := s.on["GET "+path]; a != nil {
			if x := a(req); x != nil {
				return x, nil
			}
		}
		name, ok := files[path]
		if !ok {
			return Error(404, "not_found"), nil
		}
		return &Answer{Status: 200, Body: clone(s.data[name])}, nil
	}
	if r.Header.Get("X-CSRF-Token") != csrf {
		return Error(403, "csrf"), nil
	}
	if path == "/session" {
		delete(s.live, id)
		return &Answer{Status: 204}, nil
	}
	s.sent = append(s.sent, req)
	own := s.on[r.Method+" "+path]
	call := func() *Answer { return own(req) }
	if own == nil {
		call = nil
	}
	twice := r.Method == "PUT" && strings.HasSuffix(path, "/address") || r.Method == "POST" && (strings.HasPrefix(path, "/power/") || path == "/system/update/rollback" || path == "/system/update/apply" && req.Body["when"] == "now")
	if twice {
		token, _ := req.Body["confirm"].(string)
		if token != "" && s.conf[token] == path {
			delete(s.conf, token)
			return &Answer{Status: 202, Body: map[string]any{}}, call
		}
		if token != "" {
			return Error(409, "confirmation_invalid"), nil
		}
		s.seq++
		token = fmt.Sprint("t", s.seq)
		s.conf[token] = path
		if r.Method != "PUT" {
			call = nil // the own answer is for the second step
		}
		return &Answer{Status: 409, Body: map[string]any{"error": "confirmation_required", "message": "", "confirm_token": token,
			"expires_in": 60, "inhibitors": s.data["power"]["inhibitors"]}}, call
	}
	if path == "/storage/plan" {
		return &Answer{Status: 200, Body: clone(s.data["plan"])}, call
	}
	return &Answer{Status: 204}, call
}

// ForgetTokens makes the confirmations given out invalid.
func (s *Server) ForgetTokens() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.conf = map[string]string{}
}

// clone keeps an answer apart from later edits.
func clone(v map[string]any) map[string]any {
	b, _ := json.Marshal(v)
	var out map[string]any
	_ = json.Unmarshal(b, &out)
	return out
}
