// SPDX-License-Identifier: MPL-2.0

package main

import (
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"testing"
)

func TestRedirect(t *testing.T) {
	cases := []struct{ addr, host, path, want string }{
		{":443", "kinolune.local", "/network?x=1", "https://kinolune.local/network?x=1"},
		{":443", "192.168.1.20:80", "/", "https://192.168.1.20/"},
		{":8443", "nas", "/a", "https://nas:8443/a"},
		{":443", "[fd00::5]:80", "/", "https://[fd00::5]/"},
	}
	for _, c := range cases {
		h := redirect(c.addr)
		r := httptest.NewRequest("GET", "http://x"+c.path, nil)
		r.Host = c.host
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != http.StatusMovedPermanently || w.Header().Get("Location") != c.want {
			t.Errorf("%+v: %d %q", c, w.Code, w.Header().Get("Location"))
		}
	}
	w := httptest.NewRecorder()
	redirect(":443").ServeHTTP(w, httptest.NewRequest("GET", "http://x/health", nil))
	if w.Code != 200 {
		t.Fatalf("/health on http: %d", w.Code)
	}
}

func TestSplitList(t *testing.T) {
	if got := splitList(" wheel, ,alpha-admin "); !slices.Equal(got, []string{"wheel", "alpha-admin"}) {
		t.Fatal(got)
	}
}

// The socket systemd passes is found by its name; the others are closed.
func TestConsoleFromSystemd(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("descriptors are passed on Linux")
	}
	dir := t.TempDir()
	var files []*os.File
	for _, n := range []string{"other", "console"} {
		ln, err := net.Listen("unix", filepath.Join(dir, n))
		if err != nil {
			t.Fatal(err)
		}
		defer ln.Close()
		f, err := ln.(*net.UnixListener).File()
		if err != nil {
			t.Fatal(err)
		}
		files = append(files, f)
	}
	ln, err := consoleFrom(files, []string{"other", "console"})
	if err != nil || ln == nil || filepath.Base(ln.Addr().String()) != "console" {
		t.Fatalf("%v %v", ln, err)
	}
	ln.Close()
	if ln, err := consoleFrom(nil, nil); ln != nil || err != nil {
		t.Fatalf("no descriptors: %v %v", ln, err)
	}
}

func TestConsoleSocketPath(t *testing.T) {
	if ln, err := consoleListener(""); ln != nil || err != nil {
		t.Fatalf("%v %v", ln, err)
	}
	file := filepath.Join(t.TempDir(), "f")
	if err := os.WriteFile(file, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if ln, err := consoleListener(file); err == nil {
		ln.Close()
		t.Fatal("replaced a file that is not a socket")
	}
}
