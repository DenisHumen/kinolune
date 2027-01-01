// SPDX-License-Identifier: MPL-2.0

package tasks

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func store(t *testing.T) *Store {
	return &Store{Dir: t.TempDir(), Live: t.TempDir(), Boot: func() string { return "one" }, Every: 5 * time.Millisecond}
}

func list(t *testing.T, s *Store) []Task {
	t.Helper()
	l, err := s.List()
	if err != nil {
		t.Fatal(err)
	}
	return l
}

func TestRun(t *testing.T) {
	s := store(t)
	if err := s.Ask("backup/a", "anna"); err != nil {
		t.Fatal(err)
	}
	err := s.Run(t.Context(), "backup/a", Task{Kind: "backup", Object: "NAS"}, func(context.Context) float64 { return 0.25 }, func(context.Context) error {
		for end := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
			l := list(t, s)
			if l[0].Progress != nil {
				if l[0].State != Running || *l[0].Progress != 0.25 || l[0].User != "anna" || l[0].End != nil {
					t.Errorf("%+v", l[0])
				}
				return nil
			}
			if time.Now().After(end) {
				return errors.New("no progress")
			}
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	// The wish was used up: the next one is the server's own.
	_ = s.Run(t.Context(), "backup/a", Task{Kind: "backup"}, nil, func(context.Context) error { return errors.New("the disk\nis full") })
	l := list(t, s)
	if len(l) != 2 || l[1].State != OK || l[1].End == nil || l[0].State != Failed || l[0].Error != "the disk is full" || l[0].User != "" {
		t.Errorf("%+v", l)
	}
	if left, _ := os.ReadDir(s.Live); len(left) != 0 {
		t.Errorf("left behind: %v", left)
	}
}

func TestStop(t *testing.T) {
	s := store(t)
	err := s.Run(t.Context(), "", Task{Kind: "scrub", CanStop: true}, nil, func(ctx context.Context) error {
		if _, err := s.Stop(list(t, s)[0].ID); err != nil {
			t.Error(err)
		}
		<-ctx.Done()
		return ctx.Err()
	})
	if l := list(t, s); err == nil || l[0].State != Stopped || l[0].Error != "" {
		t.Errorf("%v %+v", err, l)
	}
	// Ended, unknown, not to be stopped, not an id at all.
	_ = s.Run(t.Context(), "", Task{Kind: "restore"}, nil, func(ctx context.Context) error {
		for _, x := range list(t, s) {
			if _, err := s.Stop(x.ID); !errors.Is(err, ErrNotRunning) {
				t.Errorf("%+v: %v", x, err)
			}
		}
		if _, err := s.Stop("../../etc/passwd"); !errors.Is(err, ErrNotRunning) {
			t.Error(err)
		}
		return ctx.Err()
	})
	// The machine goes down.
	ctx, down := context.WithCancel(t.Context())
	_ = s.Run(ctx, "", Task{Kind: "scrub", CanStop: true}, nil, func(ctx context.Context) error { down(); return ctx.Err() })
	if l := list(t, s); l[0].State != Cut {
		t.Errorf("%+v", l[0])
	}
}

// A program that is killed cannot say anything: the lock tells.
func TestKilled(t *testing.T) {
	if dir := os.Getenv("TASKS_CHILD"); dir != "" {
		s := &Store{Dir: filepath.Join(dir, "d"), Live: filepath.Join(dir, "l"), Boot: func() string { return "one" }}
		for _, k := range []string{"backup", "update_apply"} {
			if _, err := s.Begin(Task{Kind: k, Reboot: k == "update_apply"}); err != nil {
				fmt.Println(err)
			}
		}
		fmt.Println("begun")
		time.Sleep(time.Minute)
		return
	}
	for boot, want := range map[string]string{"one": Cut, "two": OK} {
		dir := t.TempDir()
		s := &Store{Dir: filepath.Join(dir, "d"), Live: filepath.Join(dir, "l"), Boot: func() string { return boot }}
		_ = os.Mkdir(s.Dir, 0o755)
		_ = os.Mkdir(s.Live, 0o755)
		cmd := exec.Command(os.Args[0], "-test.run=^TestKilled$")
		cmd.Env = append(os.Environ(), "TASKS_CHILD="+dir)
		out, _ := cmd.StdoutPipe()
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		b := make([]byte, 100)
		if n, _ := out.Read(b); !strings.HasPrefix(string(b[:n]), "begun") {
			t.Fatalf("%s", b[:n])
		}
		for _, x := range list(t, s) {
			if x.State != Running {
				t.Errorf("%+v", x)
			}
		}
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		for _, x := range list(t, s) {
			if w := map[string]string{"backup": Cut, "update_apply": want}[x.Kind]; x.State != w || x.End == nil {
				t.Errorf("boot %s: %+v, not %s", boot, x, w)
			}
		}
		if left, _ := os.ReadDir(s.Live); len(left) != 0 {
			t.Errorf("left behind: %v", left)
		}
	}
}

func TestLimits(t *testing.T) {
	s := store(t)
	now := time.Unix(1.8e9, 0)
	s.Now = func() time.Time { return now }
	first, err := s.Begin(Task{Kind: "long"})
	if err != nil {
		t.Fatal(err)
	}
	old, _ := s.Begin(Task{Kind: "old"})
	_ = old.End(OK, "")
	now = now.Add(MaxAge + time.Hour)
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			for range 3 {
				a, err := s.Begin(Task{Kind: "new"})
				if err != nil {
					t.Error(err)
					return
				}
				_ = a.End(OK, strings.Repeat("я", 9000))
			}
		})
	}
	wg.Wait()
	l := list(t, s)
	if len(l) != 25 || l[24].Kind != "long" || l[24].State != Running {
		t.Errorf("%d %+v", len(l), l[len(l)-1])
	}
	_ = s.change(func(l []Task) []Task {
		for range MaxCount {
			l = append(l, Task{ID: "0000000000000000", Kind: "many", State: OK, Start: now})
		}
		return l
	})
	l = list(t, s)
	if len(l) != MaxCount || l[len(l)-1].Kind != "long" {
		t.Errorf("%d, the last is %s", len(l), l[len(l)-1].Kind)
	}
	if err := first.End(OK, ""); err != nil {
		t.Error(err)
	}
	if fi, _ := os.Stat(s.path()); fi.Mode().Perm() != 0o660 {
		t.Error(fi.Mode())
	}
	// Damaged: it begins anew.
	_ = os.WriteFile(s.path(), []byte("{"), 0o660)
	if l := list(t, s); len(l) != 0 {
		t.Errorf("%+v", l)
	}
}

// The web daemon may write in both folders: it must not make root read or
// change another file through a link.
func TestLinks(t *testing.T) {
	s := store(t)
	secret := filepath.Join(t.TempDir(), "secret")
	_ = os.WriteFile(secret, []byte("key"), 0o600)
	_ = os.Symlink(secret, s.askFile("k"))
	if u := s.asked("k"); u != "" {
		t.Error(u)
	}
	_ = os.Symlink(secret, filepath.Join(s.Dir, "lock"))
	if _, err := s.Begin(Task{Kind: "x"}); err == nil {
		t.Error("the lock is a link")
	}
	if fi, _ := os.Stat(secret); fi.Mode().Perm() != 0o600 {
		t.Error(fi.Mode())
	}
}

func TestWithoutAPlace(t *testing.T) {
	s := &Store{Dir: "/nonexistent", Live: "/nonexistent"}
	ran := false
	if err := s.Run(t.Context(), "x", Task{Kind: "x"}, nil, func(context.Context) error { ran = true; return nil }); err != nil || !ran {
		t.Errorf("%v %v", err, ran)
	}
}
