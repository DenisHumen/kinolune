// SPDX-License-Identifier: MPL-2.0

package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestReadVersion(t *testing.T) {
	p := filepath.Join(t.TempDir(), "version")
	os.WriteFile(p, []byte("ALPHA_OS_VERSION=45.20261120.1\nALPHA_IMAGE_REPO=ghcr.io/denishumen/alpha-os\n\nbroken\n"), 0o644)
	v := readVersion(p)
	if v["ALPHA_OS_VERSION"] != "45.20261120.1" || v["ALPHA_IMAGE_REPO"] != "ghcr.io/denishumen/alpha-os" || len(v) != 2 {
		t.Fatalf("version = %v", v)
	}
	if len(readVersion(filepath.Join(t.TempDir(), "missing"))) != 0 {
		t.Fatal("missing file must give an empty map")
	}
}

func TestListenCreatesPrivateSocket(t *testing.T) {
	dir, err := os.MkdirTemp("", "au")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "run", "api.sock")
	os.Unsetenv("LISTEN_PID")
	for i := 0; i < 2; i++ { // the second run replaces a stale socket
		ln, err := listen(path, "")
		if err != nil {
			t.Fatalf("listen: %v", err)
		}
		fi, err := os.Stat(path)
		if err != nil || fi.Mode().Perm() != 0o660 || fi.Mode()&os.ModeSocket == 0 {
			t.Fatalf("socket mode %v %v", fi.Mode(), err)
		}
		if i == 0 {
			// Simulate a crash: the file stays behind.
			ln.(interface{ SetUnlinkOnClose(bool) }).SetUnlinkOnClose(false)
		}
		ln.Close()
	}
}

// DIST-036: without systemd both sockets are created; no session socket
// unless asked for.
func TestListenersCreateTheSessionSocket(t *testing.T) {
	dir, err := os.MkdirTemp("", "au")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	os.Unsetenv("LISTEN_PID")
	api, session := filepath.Join(dir, "api.sock"), filepath.Join(dir, "session.sock")
	s, err := listeners(api, "", session, "")
	if err != nil || s.activated || s.api == nil || s.session == nil {
		t.Fatalf("listeners: %+v %v", s, err)
	}
	if fi, err := os.Stat(session); err != nil || fi.Mode().Perm() != 0o660 {
		t.Fatalf("session socket: %v %v", fi, err)
	}
	s.api.Close()
	s.session.Close()
	s, err = listeners(api, "", "", "")
	if err != nil || s.session != nil {
		t.Fatalf("no session socket asked: %+v %v", s, err)
	}
	s.api.Close()
}

// DIST-012: the rollout is on only with a key and a machine id.
func TestRolloutSource(t *testing.T) {
	dir := t.TempDir()
	key := filepath.Join(dir, "channels.pub")
	id := filepath.Join(dir, "machine-id")
	if _, err := rolloutSource("https://x/{channel}.json", key, id); err == nil {
		t.Fatal("on without a key")
	}
	pub, err := os.ReadFile("../../internal/rollout/testdata/test.pub")
	if err != nil {
		t.Fatal(err)
	}
	other, err := os.ReadFile("../../internal/rollout/testdata/other.pub")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(key, append(pub, other...), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := rolloutSource("https://x/{channel}.json", key, id); err == nil {
		t.Fatal("on without a machine id")
	}
	if err := os.WriteFile(id, []byte("0123456789abcdef\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	src, err := rolloutSource("https://x/{channel}.json", key, id)
	if err != nil || len(src.Keys) != 2 || src.MachineID != "0123456789abcdef" {
		t.Fatalf("%+v %v", src, err)
	}
	if _, err := rolloutSource("", key, id); err == nil {
		t.Fatal("on without a URL")
	}
}
