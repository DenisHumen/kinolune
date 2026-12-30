// SPDX-License-Identifier: MPL-2.0

package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}

func (l *lockedBuffer) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.String()
}

// The page over real TLS on a recorded snapshot; the screens learn its PIN,
// and forget it when it stops.
func TestRunWeb(t *testing.T) {
	state := filepath.Join(t.TempDir(), "web.json")
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	var out lockedBuffer
	done := make(chan error, 1)
	go func() {
		done <- runWeb(ctx, []string{"--from", fixtures + "04-qemu-ci", "--listen", "127.0.0.1:0", "--redirect", "", "--state", state, "--log", ""},
			&out, &out, testEnv(t, false, false))
	}()
	url := ""
	for range 200 {
		if _, u, ok := strings.Cut(strings.TrimSpace(out.String()), "The installer is on "); ok {
			url = u
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	c := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}} // its own certificate
	r, err := c.Get(url + "/")
	if err != nil {
		t.Fatalf("%q: %v", out.String(), err)
	}
	b, _ := io.ReadAll(r.Body)
	r.Body.Close()
	if r.StatusCode != 200 || !strings.Contains(string(b), "app.js") || !strings.Contains(r.Header.Get("Content-Security-Policy"), "default-src 'none'") {
		t.Errorf("page: %d %v", r.StatusCode, r.Header)
	}
	s := readWebState(state)
	if s == nil || len(s.PIN) != 6 || s.Phase != "ready" {
		t.Fatalf("state: %+v", s)
	}
	r, err = c.Post(url+"/api/login", "application/json", strings.NewReader(`{"pin":"`+s.PIN+`"}`))
	if err != nil || r.StatusCode != 200 {
		t.Errorf("login: %v %v", r, err)
	}
	stop()
	if err := <-done; err != nil {
		t.Error(err)
	}
	if readWebState(state) != nil {
		t.Error("the PIN is still told")
	}
}

func TestRunWebNeedsRoot(t *testing.T) {
	var out bytes.Buffer
	if err := runWeb(context.Background(), nil, &out, &out, testEnv(t, false, false)); err == nil || !strings.Contains(err.Error(), "as root") {
		t.Errorf("got %v", err)
	}
}
