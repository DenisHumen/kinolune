// SPDX-License-Identifier: MPL-2.0

// Package client speaks the admin API (/api/v1) over the local socket of
// alpha-admin (DIST-039). It is the only way out of the program: every check
// (log-in, CSRF, limits, confirmations, audit) is the server's.
package client

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"reflect"
	"strconv"
	"sync"
	"time"

	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// Socket is made by alpha-admin-console.socket.
const Socket = "/run/alpha-admin/console.sock"

const (
	cookieName = "__Host-alpha_admin"
	csrfHeader = "X-CSRF-Token"
	// maxBody is more than any answer: 1000 long journal lines.
	maxBody = 16 << 20
)

// Timeouts. The server gives a slow helper 20 s for a read; building a pool
// is one request of up to 6 minutes.
const (
	ReadTimeout   = 30 * time.Second
	ChangeTimeout = 90 * time.Second
	LongTimeout   = 390 * time.Second
)

// ErrDown means that alpha-admin does not answer at all.
var ErrDown = errors.New("alpha-admin does not answer")

// ErrTimeout means that a request was sent and no answer came: whether the
// change was made is unknown.
var ErrTimeout = errors.New("no answer in time")

// Error is an error answer of the API.
type Error struct {
	Status  int
	Code    string
	Message string
	Retry   time.Duration
	// Of a 409 confirmation_required.
	Confirm    string
	Inhibitors []Inhibitor
}

func (e *Error) Error() string { return fmt.Sprintf("%s (%d): %s", e.Code, e.Status, e.Message) }

// Code is the code of an API error, "" for others.
func Code(err error) string {
	var e *Error
	if errors.As(err, &e) {
		return e.Code
	}
	return ""
}

// Client keeps the session in memory only: the cookie is Secure, so no
// cookie jar would send it over a plain socket.
type Client struct {
	hc *http.Client

	mu   sync.Mutex
	sess session
	// ending is held while a session is closed on the server: the program
	// must not end before that.
	ending sync.Mutex
}

type session struct{ cookie, csrf, user string }

// New makes a client for a unix socket.
func New(socket string) *Client {
	return NewDial(func(ctx context.Context) (net.Conn, error) {
		return (&net.Dialer{Timeout: 5 * time.Second}).DialContext(ctx, "unix", socket)
	})
}

// NewDial makes a client that connects with dial (tests).
func NewDial(dial func(context.Context) (net.Conn, error)) *Client {
	return &Client{hc: &http.Client{
		Transport: &http.Transport{
			DialContext:     func(ctx context.Context, _, _ string) (net.Conn, error) { return dial(ctx) },
			IdleConnTimeout: time.Minute,
		},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
}

// User is the administrator logged in, "" when nobody is.
func (c *Client) User() string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.sess.user
}

// swap puts in a session and returns the one before.
func (c *Client) swap(s session) session {
	c.mu.Lock()
	defer c.mu.Unlock()
	old := c.sess
	c.sess = s
	return old
}

func (c *Client) session() session {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.sess
}

// end closes s on the server. The end of the program (ctx) does not stop it:
// that is when most sessions are closed.
func (c *Client) end(ctx context.Context, s session) {
	if s.cookie != "" {
		_, _ = c.send(context.WithoutCancel(ctx), s, 5*time.Second, http.MethodDelete, "/session", nil, nil)
	}
}

// Login opens a session. An earlier one is closed on the server.
func (c *Client) Login(ctx context.Context, user, password string) error {
	var out Session
	resp, err := c.send(ctx, session{}, ReadTimeout+15*time.Second, http.MethodPost, "/session",
		map[string]string{"username": user, "password": password}, &out)
	if err != nil {
		return err
	}
	cookie := ""
	for _, k := range resp.Cookies() {
		if k.Name == cookieName {
			cookie = k.Value
		}
	}
	if cookie == "" || out.CSRF == "" {
		return &Error{Status: resp.StatusCode, Code: "system", Message: "no session in the answer"}
	}
	c.end(ctx, c.swap(session{cookie, out.CSRF, out.User}))
	return nil
}

// Logout closes the session on the server and forgets it here. When another
// Logout is already doing that, it waits for it.
func (c *Client) Logout(ctx context.Context) {
	c.ending.Lock()
	defer c.ending.Unlock()
	c.end(ctx, c.swap(session{}))
}

// Get reads path (below /api/v1) into out.
func (c *Client) Get(ctx context.Context, path string, out any) error {
	_, err := c.send(ctx, c.session(), ReadTimeout, http.MethodGet, path, nil, out)
	return err
}

// Change sends a changing request. It is never repeated by itself.
func (c *Client) Change(ctx context.Context, method, path string, body, out any) error {
	_, err := c.send(ctx, c.session(), ChangeTimeout, method, path, body, out)
	return err
}

// Long is Change for a request that works for minutes.
func (c *Client) Long(ctx context.Context, method, path string, body, out any) error {
	_, err := c.send(ctx, c.session(), LongTimeout, method, path, body, out)
	return err
}

func (c *Client) send(ctx context.Context, s session, limit time.Duration, method, path string, body, out any) (*http.Response, error) {
	ctx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://kinolune.local/api/v1"+path, rd)
	if err != nil {
		return nil, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if s.cookie != "" {
		req.Header.Set("Cookie", cookieName+"="+s.cookie)
	}
	if method != http.MethodGet && s.csrf != "" {
		req.Header.Set(csrfHeader, s.csrf)
	}
	resp, err := c.hc.Do(req)
	if err != nil {
		var op *net.OpError
		switch {
		case errors.As(err, &op) && op.Op == "dial":
			return nil, ErrDown
		case errors.Is(err, context.DeadlineExceeded):
			return nil, ErrTimeout
		case method == http.MethodGet:
			return nil, ErrDown
		}
		// The connection broke after a change was sent.
		return nil, ErrTimeout
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody))
	if err != nil {
		if errors.Is(err, context.DeadlineExceeded) || method != http.MethodGet {
			return nil, ErrTimeout
		}
		return nil, ErrDown
	}
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		return nil, apiError(resp, data)
	}
	if out != nil && len(data) > 0 {
		if err := json.Unmarshal(data, out); err != nil {
			return nil, &Error{Status: resp.StatusCode, Code: "system", Message: kit.Clean(err.Error())}
		}
		clean(reflect.ValueOf(out))
	}
	return resp, nil
}

func apiError(resp *http.Response, data []byte) error {
	var b struct {
		Error      string      `json:"error"`
		Code       string      `json:"code"` // alpha-updated: error is the text, code the code
		Message    string      `json:"message"`
		Confirm    string      `json:"confirm_token"`
		Inhibitors []Inhibitor `json:"inhibitors"`
	}
	_ = json.Unmarshal(data, &b)
	clean(reflect.ValueOf(&b))
	e := &Error{Status: resp.StatusCode, Code: b.Error, Message: b.Message, Confirm: b.Confirm, Inhibitors: b.Inhibitors}
	if b.Code != "" {
		e.Code, e.Message = b.Code, b.Error
	}
	if e.Code == "" {
		e.Code = "http_" + strconv.Itoa(resp.StatusCode)
	}
	if s, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && s > 0 {
		e.Retry = time.Duration(s) * time.Second
	}
	return e
}

// clean strips control sequences from every string of a decoded answer: a
// journal line, a disk or a network name must not drive the terminal.
func clean(v reflect.Value) {
	switch v.Kind() {
	case reflect.Pointer, reflect.Interface:
		if !v.IsNil() {
			clean(v.Elem())
		}
	case reflect.Struct:
		for i := range v.NumField() {
			if v.Type().Field(i).IsExported() {
				clean(v.Field(i))
			}
		}
	case reflect.Slice, reflect.Array:
		for i := range v.Len() {
			clean(v.Index(i))
		}
	case reflect.Map:
		for _, k := range v.MapKeys() {
			if x := v.MapIndex(k); x.Kind() == reflect.String {
				v.SetMapIndex(k, reflect.ValueOf(kit.Clean(x.String())).Convert(x.Type()))
			}
		}
	case reflect.String:
		if v.CanSet() {
			v.SetString(kit.Clean(v.String()))
		}
	}
}
