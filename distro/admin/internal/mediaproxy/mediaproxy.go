// SPDX-License-Identifier: MPL-2.0

// Package mediaproxy brings the media server into the admin backend
// (DIST-048): one address and one sign-in for the computer and for the films.
//
// Requests go to the door of the media server, a unix socket that opens only
// for the account of this daemon, and name the administrator who is signed in
// here. The browser never gets a password, a token or a cookie of the media
// server. Only the table below is forwarded: nothing that signs in, hands out
// keys or streams a film.
package mediaproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"time"
)

// DefaultSocket is the door of the media server.
const DefaultSocket = "/run/alpha-media/door.sock"

// UserHeader names the signed-in administrator; it means something only at
// the door.
const UserHeader = "X-Kinolune-System-User"

// allowed is what the media section needs: methods and a path below
// /api/v1/ of the media server; "*" is one segment.
var allowed = []struct{ methods, path string }{
	// Libraries, their folders and how a scan goes.
	{"GET POST", "libraries"},
	{"GET", "libraries/status"},
	{"POST", "libraries/scan"},
	{"PATCH DELETE", "libraries/*"},
	{"POST", "libraries/*/scan"},
	{"GET", "libraries/*/files"},
	{"GET", "folders"},
	{"GET", "folders/roots"},
	// What is in them, with posters.
	{"GET", "items"},
	{"GET", "items/*"},
	{"GET", "items/*/images/*"},
	{"GET", "search"},
	// What was not recognised.
	{"GET", "review"},
	{"GET", "review/poster"},
	{"PUT", "review/*"},
	{"POST", "review/*/search"},
	// Deleted films.
	{"GET POST", "deletions"},
	{"POST", "deletions/plan"},
	{"DELETE", "deletions/*/*"},
	{"POST", "deletions/*/*/restore"},
	// Work, and who watches what.
	{"GET POST", "jobs"},
	{"GET DELETE", "jobs/*"},
	{"POST", "jobs/*/*"},
	{"GET", "system/activity"},
	{"GET", "system/log"},
	{"GET", "system/network"},
	{"PUT", "system/name"},
	{"GET PUT", "system/language"},
	{"GET PUT DELETE", "system/account"},
	{"POST DELETE", "system/account/sign-in"},
	{"GET", "transcode/hwaccel"},
	{"POST", "transcode/hwaccel/test"},
	// People and their devices: a code to sign a phone in.
	{"GET POST", "users"},
	{"PATCH DELETE", "users/*"},
	{"GET", "devices"},
	{"DELETE", "devices/*"},
	{"POST", "pair/invite"},
	// Space.
	{"GET", "storage"},
	{"GET", "storage/trash"},
	{"DELETE", "storage/trash/*"},
	{"POST", "storage/trash/*/restore"},
}

// Find says whether method on sub (an escaped path below /api/v1/ of the
// media server) is forwarded, and whether another method on it is.
func Find(method, sub string) (ok, pathKnown bool) {
	parts := strings.Split(sub, "/")
	for _, p := range parts {
		if plain, err := url.PathUnescape(p); err != nil || plain == "" || plain == "." || plain == ".." {
			return false, false
		}
	}
	// "libraries/scan" is not a library called "scan": an exact line wins.
	exact := false
	for _, a := range allowed {
		want := strings.Split(a.path, "/")
		if len(want) != len(parts) {
			continue
		}
		match, literal := true, true
		for i, w := range want {
			if w == "*" {
				literal = false
			} else if w != parts[i] {
				match = false
			}
		}
		if !match || (exact && !literal) {
			continue
		}
		exact = exact || literal
		pathKnown = true
		ok = false
		for _, m := range strings.Fields(a.methods) {
			ok = ok || m == method
		}
		if ok || literal {
			return ok, true
		}
	}
	return ok, pathKnown
}

// User is a person of the system, for the media server.
type User struct {
	Name  string `json:"name"`
	Admin bool   `json:"admin"`
}

// ErrDown: the media server does not answer at its door.
var ErrDown = errors.New("the media server does not answer")

// Client talks to the door.
type Client struct {
	Socket    string
	transport http.RoundTripper
}

// New returns a client for socket (DefaultSocket when empty).
func New(socket string) *Client {
	if socket == "" {
		socket = DefaultSocket
	}
	return &Client{Socket: socket, transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			d := net.Dialer{Timeout: 5 * time.Second}
			return d.DialContext(ctx, "unix", socket)
		},
		MaxIdleConns:          8,
		MaxIdleConnsPerHost:   8,
		IdleConnTimeout:       30 * time.Second,
		ResponseHeaderTimeout: 60 * time.Second,
	}}
}

// ours are the headers the admin backend sets itself on every answer.
var ours = []string{
	"Content-Security-Policy", "X-Content-Type-Options", "X-Frame-Options", "Referrer-Policy",
	"Cross-Origin-Opener-Policy", "Cross-Origin-Resource-Policy", "Set-Cookie", "Strict-Transport-Security",
}

// Forward sends r to sub (escaped, below /api/v1/) as user and the answer to
// w. fail writes the answer when there is none.
func (c *Client) Forward(w http.ResponseWriter, r *http.Request, user, sub string, fail func(error)) {
	path, err := url.PathUnescape(sub)
	if err != nil {
		fail(err)
		return
	}
	proxy := &httputil.ReverseProxy{
		Transport: c.transport,
		Rewrite: func(p *httputil.ProxyRequest) {
			out := p.Out
			out.URL.Scheme, out.URL.Host, out.Host = "http", "alpha-media", "alpha-media"
			out.URL.Path, out.URL.RawPath = "/api/v1/"+path, "/api/v1/"+sub
			out.URL.RawQuery = p.In.URL.RawQuery
			// Nothing of the session here goes there.
			out.Header = http.Header{UserHeader: {user}}
			for _, h := range []string{"Accept", "Accept-Language", "Content-Type", "If-None-Match", "If-Modified-Since"} {
				if v := p.In.Header.Get(h); v != "" {
					out.Header.Set(h, v)
				}
			}
		},
		ModifyResponse: func(resp *http.Response) error {
			// 401 would tell the page that its own session ended.
			if resp.StatusCode == http.StatusUnauthorized {
				return fmt.Errorf("the media server refused %s", user)
			}
			for _, h := range ours {
				resp.Header.Del(h)
			}
			// Posters say how long they keep; everything else is for now.
			if resp.Header.Get("Cache-Control") == "" {
				resp.Header.Set("Cache-Control", "no-store")
			}
			w.Header().Del("Cache-Control")
			return nil
		},
		ErrorHandler: func(_ http.ResponseWriter, _ *http.Request, err error) {
			var dial *net.OpError
			if errors.As(err, &dial) && dial.Op == "dial" {
				err = fmt.Errorf("%w: %v", ErrDown, err)
			}
			fail(err)
		},
	}
	proxy.ServeHTTP(w, r)
}

// SetUsers tells the media server who the people of the system are now.
func (c *Client) SetUsers(ctx context.Context, users []User) error {
	return c.tell(ctx, http.MethodPut, "/system/users", map[string]any{"users": users})
}

// SetNotices brings what the owner should know; the app at home asks the
// media server for it (DIST-073).
func (c *Client) SetNotices(ctx context.Context, notices any) error {
	return c.tell(ctx, http.MethodPut, "/system/notices", map[string]any{"notices": notices})
}

// PasswordChanged signs the devices of user out.
func (c *Client) PasswordChanged(ctx context.Context, user string) error {
	return c.tell(ctx, http.MethodPost, "/system/users/"+url.PathEscape(user)+"/password-changed", nil)
}

// Error is an answer of the media server that is not a success.
type Error struct{ Status int }

func (e *Error) Error() string {
	return fmt.Sprintf("the media server: %d %s", e.Status, http.StatusText(e.Status))
}

// Do asks the media server as user (path below /api/v1/); out may be nil.
func (c *Client) Do(ctx context.Context, user, method, path string, body, out any) error {
	return c.do(ctx, user, method, "/api/v1/"+path, body, out)
}

func (c *Client) tell(ctx context.Context, method, path string, body any) error {
	return c.do(ctx, "", method, path, body, nil)
}

func (c *Client) do(ctx context.Context, user, method, path string, body, out any) error {
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://alpha-media"+path, r)
	if err != nil {
		return err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if user != "" {
		req.Header.Set(UserHeader, user)
	}
	resp, err := c.transport.RoundTrip(req)
	if err != nil {
		return fmt.Errorf("%w: %v", ErrDown, err)
	}
	defer resp.Body.Close()
	defer func() { _, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64<<10)) }()
	if resp.StatusCode >= 300 {
		return &Error{resp.StatusCode}
	}
	if out == nil {
		return nil
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(out)
}
