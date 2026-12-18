// SPDX-License-Identifier: MPL-2.0

package api

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func fakeProc(t *testing.T, pid int, comm string, start string) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "1234"), 0o755); err != nil {
		t.Fatal(err)
	}
	// Fields 3–21, then 22 (start time), then more.
	fields := []string{"S"}
	for i := 4; i <= 21; i++ {
		fields = append(fields, "0")
	}
	fields = append(fields, start, "0", "0")
	stat := "1234 (" + comm + ") " + strings.Join(fields, " ") + "\n"
	if err := os.WriteFile(filepath.Join(dir, "1234", "stat"), []byte(stat), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestStartTimeSkipsTheCommandName(t *testing.T) {
	proc := fakeProc(t, 1234, "kinolune (main) 7", "987654")
	got, err := startTime(proc, 1234)
	if err != nil || got != 987654 {
		t.Fatalf("startTime = %d, %v", got, err)
	}
	if _, err := startTime(proc, 999); err == nil {
		t.Fatal("no such process: no error")
	}
}

// pkcheck stands in for the real one: it records its arguments and exits
// with the code in the file next to it.
func fakePkcheck(t *testing.T, code string) (string, string) {
	t.Helper()
	dir := t.TempDir()
	args := filepath.Join(dir, "args")
	script := "#!/bin/sh\necho \"$@\" > " + args + "\nexit " + code + "\n"
	path := filepath.Join(dir, "pkcheck")
	if err := os.WriteFile(path, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return path, args
}

func TestPkcheckAnswers(t *testing.T) {
	proc := fakeProc(t, 1234, "kinolune", "4242")
	for _, c := range []struct {
		code    string
		allowed bool
		err     bool
	}{
		{"0", true, false},
		{"1", false, false}, // not authorized
		{"2", false, false}, // would ask a password
		{"3", false, false},
		{"127", false, true},
	} {
		path, args := fakePkcheck(t, c.code)
		p := Pkcheck{Path: path, Proc: proc}
		ok, err := p.Allowed(context.Background(), Cred{UID: 1000, GID: 1000, PID: 1234})
		if ok != c.allowed || (err != nil) != c.err {
			t.Errorf("exit %s: allowed %v err %v", c.code, ok, err)
		}
		got, _ := os.ReadFile(args)
		if want := "--action-id org.kinolune.os-update.manage --process 1234,4242,1000\n"; string(got) != want {
			t.Errorf("exit %s: pkcheck %q", c.code, got)
		}
	}
	if ok, err := (Pkcheck{Proc: proc}).Allowed(context.Background(), Cred{}); ok || err == nil {
		t.Fatal("unknown peer allowed")
	}
}
