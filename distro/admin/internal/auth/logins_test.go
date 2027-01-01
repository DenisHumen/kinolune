// SPDX-License-Identifier: MPL-2.0

package auth

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestLogins(t *testing.T) {
	file := filepath.Join(t.TempDir(), "logins.json")
	l := &Logins{File: file, Keep: 4}
	t0 := time.Date(2027, 1, 1, 12, 0, 0, 0, time.UTC)
	add := func(min int, user, addr string, failed int) {
		t.Helper()
		if err := l.Add(Login{Time: t0.Add(time.Duration(min) * time.Minute), User: user, Addr: addr, Failed: failed}); err != nil {
			t.Fatal(err)
		}
	}
	add(0, "anna", "a", 0)
	add(1, "anna", "b", 1)
	add(2, "", "b", 1)
	add(3, "anna", "b", 1)
	add(4, "anna", "b", 1)
	got := l.List("")
	if len(got) != 3 || got[0].User != "anna" || got[0].Failed != 3 || got[1].User != "" || got[2].Failed != 0 {
		t.Fatalf("%+v", got)
	}
	add(65, "anna", "b", 1) // an hour later it is another line
	add(66, "boris", "c", 0)
	again := &Logins{File: file}
	got = again.List("")
	if len(got) != 4 || got[0].User != "boris" || got[1].Failed != 1 || got[2].Failed != 3 || got[3].User != "" {
		t.Fatalf("read again: %+v", got)
	}
	if got = again.List("boris"); len(got) != 1 {
		t.Errorf("of boris: %+v", got)
	}
	if i, err := os.Stat(file); err != nil || i.Mode().Perm() != 0o600 {
		t.Errorf("%v %v", i.Mode(), err)
	}
	// A spoiled file is an empty list, not a failed log-in.
	if err := os.WriteFile(file, []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	if l = (&Logins{File: file}); len(l.List("")) != 0 || l.Add(Login{Time: t0, User: "anna"}) != nil {
		t.Error("a spoiled file")
	}
}

func TestSessionsList(t *testing.T) {
	now := time.Unix(1000, 0)
	s := NewStore()
	s.Now = func() time.Time { return now }
	s.Create("anna", 1000, RoleAdmin, "a", "", "Firefox")
	now = now.Add(time.Minute)
	tok, b := s.Create("boris", 1001, RoleUser, "b", "", "")
	all := s.List("")
	if len(all) != 2 || all[0].User != "boris" || all[1].Agent != "Firefox" || all[0].ID == all[1].ID || len(s.List("anna")) != 1 {
		t.Fatalf("%+v", all)
	}
	if _, ok := s.End(b.ID, "anna"); ok {
		t.Error("anna ended the session of boris")
	}
	if x, ok := s.End(b.ID, ""); !ok || x.User != "boris" {
		t.Error("not ended")
	}
	if _, ok := s.Get(tok); ok {
		t.Error("an ended session still works")
	}
	if _, ok := s.Get(b.ID); ok {
		t.Error("the name of a session opens it")
	}
}
