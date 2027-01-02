// SPDX-License-Identifier: MPL-2.0

package main

import (
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestPick(t *testing.T) {
	for _, c := range []struct {
		name string
		args []string
		env  map[string]string
		pipe bool
		want mode
	}{
		{"ssh", nil, map[string]string{"TERM": "xterm-256color", "LANG": "uk_UA.UTF-8"}, false, mode{lang: "uk", mouse: true}},
		{"flag before the system", []string{"--lang", "en"}, map[string]string{"TERM": "xterm", "LANG": "ru_RU.UTF-8"}, false, mode{lang: "en", mouse: true}},
		{"tty1", []string{"--screen"}, map[string]string{"TERM": "linux", "LANG": "ru_RU.UTF-8"}, false, mode{lang: "ru", follow: true, linux: true, screen: true}},
		{"a shell of the server", nil, map[string]string{"TERM": "linux", "LANG": "C.UTF-8"}, false, mode{lang: "en", follow: true, linux: true}},
		{"serial", nil, map[string]string{"TERM": "vt220", "LANG": "en_US.UTF-8"}, false, mode{lang: "en", serial: true}},
		{"no UTF-8", nil, map[string]string{"TERM": "linux", "LANG": "C"}, false, mode{lang: "en", follow: true, linux: true, ascii: true}},
		{"NO_COLOR", nil, map[string]string{"TERM": "linux", "LANG": "en_US.UTF-8", "NO_COLOR": "1"}, false, mode{lang: "en", linux: true, plain: true}},
		{"dumb", nil, map[string]string{"TERM": "dumb", "LANG": "en_US.UTF-8"}, false, mode{lang: "en", plain: true}},
		{"variable", nil, map[string]string{"TERM": "linux", "LANG": "en_US.UTF-8", "KINOLUNE_TUI": "plain"}, false, mode{lang: "en", linux: true, plain: true}},
		{"piped", nil, map[string]string{"TERM": "linux", "LANG": "en_US.UTF-8"}, true, mode{lang: "en", linux: true, plain: true}},
	} {
		f, err := parse(c.args, io.Discard)
		if err != nil {
			t.Fatal(c.name, err)
		}
		if got := pick(f, func(k string) string { return c.env[k] }, !c.pipe); got != c.want {
			t.Errorf("%s: %+v, want %+v", c.name, got, c.want)
		}
	}
	for _, args := range [][]string{{"--lang", "de"}, {"x"}, {"--nope"}} {
		if _, err := parse(args, io.Discard); err == nil {
			t.Error(args, "accepted")
		}
	}
}

func TestCursor(t *testing.T) {
	if w, h, ok := cursor("x\x1b[50;132R"); !ok || w != 132 || h != 50 {
		t.Error(w, h, ok)
	}
	for _, s := range []string{"", "\x1b[R", "\x1b[0;0R"} {
		if _, _, ok := cursor(s); ok {
			t.Errorf("%q", s)
		}
	}
}

// The program reaches the system only through alpha-admin (ADR «console TUI
// over the local API»): no D-Bus, no sockets of the helpers, no commands.
func TestOnlyTheAPI(t *testing.T) {
	out, err := exec.Command("go", "list", "-deps", ".").Output()
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range strings.Fields(string(out)) {
		if strings.Contains(p, "dbus") || strings.Contains(p, "distro/admin") {
			t.Error("imports", p)
		}
	}
	err = filepath.WalkDir(filepath.Join("..", ".."), func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return err
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		for _, bad := range []string{"alpha-admin/auth", "alpha-admin/priv", "alpha-admin/storage", "alpha-admin-auth", "alpha-admin-priv", "alpha-admin-storage", "/run/alpha-updated", `"os/exec"`} {
			if strings.Contains(string(b), bad) {
				t.Errorf("%s contains %s", path, bad)
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}
