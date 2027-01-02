// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// withFolder: an installed app that was given the films of the pool "tank".
func (s *system) withFolder(pool string) string {
	s.t.Helper()
	films := filepath.Join(s.m.Render.Pools, "tank/media/Films")
	a := good()
	a.Pool, a.Services[0].Mounts = pool, []Mount{{Folder: films, Target: "/films"}}
	if _, err := s.m.Install(context.Background(), a); err != nil {
		s.t.Fatal(err)
	}
	if err := s.work(0); err != nil {
		s.t.Fatal(err)
	}
	return films
}

// BUG-880: systemd does not start the containers when a folder cannot be
// opened, and the page said only "stopped".
func TestFolderThatIsGone(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	films := s.withFolder("big")
	if v := s.m.List(ctx)[0]; v.Error != "" {
		t.Errorf("all is well: %+v", v.State)
	}
	if err := os.Rename(films, films+" old"); err != nil {
		t.Fatal(err)
	}
	// It runs on with the folder it has open.
	if v := s.m.List(ctx)[0]; v.Error != "" || v.Status.State != "running" {
		t.Errorf("%+v %+v", v.State, v.Status)
	}
	// After a restart of the computer nothing starts.
	s.units = map[string]bool{}
	if v := s.m.List(ctx)[0]; v.Error != ErrFolder || v.Detail != films {
		t.Errorf("nobody says why: %+v", v.State)
	}
	if a := s.app(); a.Error != "" {
		t.Errorf("it is in the record: %+v", a.State)
	}
	var inv *Invalid
	if _, err := s.m.Power(ctx, "web", true); !errors.As(err, &inv) || inv.Problems[0].Code != "folder_gone" || inv.Problems[0].Value != films {
		t.Errorf("started without its folder: %v", err)
	}
	// "Restart" is a stop and a start: the page goes on saying why it is off,
	// and the app starts with the computer when the folder is back.
	_, _ = s.m.Power(ctx, "web", false)
	_, _ = s.m.Power(ctx, "web", true)
	if v := s.m.List(ctx)[0]; v.Error != ErrFolder || v.Stopped || !s.enabled[v.Target()] || len(s.units) > 0 {
		t.Errorf("nobody says why after a restart: %+v %v %v", v.State, s.enabled, s.units)
	}
	// A person has stopped it: that is no trouble, and it can be told to stop.
	if _, err := s.m.Power(ctx, "web", false); err != nil {
		t.Error(err)
	}
	if v := s.m.List(ctx)[0]; v.Error != "" {
		t.Errorf("%+v", v.State)
	}
	// The folder has its name again.
	_ = os.Rename(films+" old", films)
	if _, err := s.m.Power(ctx, "web", true); err != nil || s.m.List(ctx)[0].Status.State != "running" {
		t.Error(err)
	}
	// Its storage is away, the one with the data is not.
	s.units = map[string]bool{}
	s.away["tank"] = true
	_ = os.Rename(films, films+" old")
	if v := s.m.List(ctx)[0]; v.Error != ErrPoolAway {
		t.Errorf("%+v", v.State)
	}
	if _, err := s.m.Power(ctx, "web", true); wasRefused(err) != "pool_away" {
		t.Error(err)
	}
}

// BUG-880: the folders could not be opened for another reason.
func TestFoldersThatDoNotOpen(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	a := s.installed()
	s.units = map[string]bool{}
	_, _ = s.m.SetAutostart(ctx, "web", false)
	if v := s.m.List(ctx)[0]; v.Error != "" {
		t.Errorf("it was not to start: %+v", v.State)
	}
	s.failed = a.foldersUnit()
	if v := s.m.List(ctx)[0]; v.Error != ErrStart || v.Detail == "" {
		t.Errorf("%+v", v.State)
	}
}

// BUG-882: the system disk and the pool are two places, and only one of them
// gets room when files are deleted.
func TestWhichDiskIsFull(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	s.pullErr = errors.New("writing blob: storing blob: write /var/tmp/x: no space left on device")
	if _, err := s.m.Install(ctx, good()); err != nil {
		t.Fatal(err)
	}
	_ = s.work(0)
	if a := s.app(); a.Error != ErrSystemFull {
		t.Errorf("the images are on the system disk: %+v", a.State)
	}
	// The same through other reasons around it.
	if f := new(failure); !errors.As(why(ErrStart, errors.Join(errors.New("x"), why(ErrSystemFull, s.pullErr))), &f) || f.why != ErrSystemFull {
		t.Error(f.why)
	}
	if f := new(failure); !errors.As(why(ErrFailed, s.pullErr), &f) || f.why != ErrNoRoom {
		t.Error(f.why)
	}
}

// BUG-886: the system before has an /etc without the units of apps that were
// installed later, and without the numbers of their users.
func TestAppsAfterAReturnOfTheSystem(t *testing.T) {
	ctx := context.Background()
	back := func(s *system) {
		for _, p := range []string{s.m.Render.Units, s.m.Render.Quadlets, s.m.Ranges[0]} {
			if err := os.RemoveAll(p); err != nil {
				t.Fatal(err)
			}
		}
		s.units, s.enabled = map[string]bool{}, map[string]bool{}
		s.m.Tidy(ctx)
	}
	s := newSystem(t)
	a := s.installed()
	back(s)
	if b, _ := os.ReadFile(s.m.Ranges[0]); !strings.HasPrefix(string(b), "containers:") {
		t.Errorf("no numbers for users: %q", b)
	}
	if !s.enabled[a.Target()] || !s.units[a.ServiceUnit("main")] {
		t.Errorf("it stays off: %v %v", s.enabled, s.units)
	}
	// Not with the computer: it is there, and waits for a person.
	_, _ = s.m.SetAutostart(ctx, "web", false)
	back(s)
	if s.enabled[a.Target()] || len(s.units) > 0 || !s.loaded(a.Target()) {
		t.Errorf("started by itself: %v %v", s.enabled, s.units)
	}
	_, _ = s.m.SetAutostart(ctx, "web", true)
	_, _ = s.m.Power(ctx, "web", false)
	back(s)
	if s.enabled[a.Target()] || len(s.units) > 0 {
		t.Errorf("a person has stopped it: %v %v", s.enabled, s.units)
	}
}

// BUG-886: the system before knows the app, but not whether it was switched on
// or off since.
func TestAppSwitchedBeforeAReturnOfTheSystem(t *testing.T) {
	ctx := context.Background()
	s := newSystem(t)
	a := s.installed()
	s.units, s.enabled = map[string]bool{}, map[string]bool{}
	s.m.Tidy(ctx)
	if !s.enabled[a.Target()] || !s.units[a.ServiceUnit("main")] {
		t.Errorf("it stays off: %v %v", s.enabled, s.units)
	}
	_, _ = s.m.Power(ctx, "web", false)
	s.units, s.enabled = map[string]bool{a.ServiceUnit("main"): true}, map[string]bool{a.Target(): true}
	s.m.Tidy(ctx)
	if s.enabled[a.Target()] || len(s.units) > 0 {
		t.Errorf("a person has stopped it: %v %v", s.enabled, s.units)
	}
	// What is right already is left alone.
	n := len(s.calls)
	s.m.Tidy(ctx)
	for _, c := range s.calls[n:] {
		if !strings.Contains(c, "is-enabled") {
			t.Errorf("not needed: %s", c)
		}
	}
}
