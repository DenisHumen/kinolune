// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"path"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

var t0 = time.Date(2026, 12, 20, 12, 30, 0, 0, time.Local)

func TestDue(t *testing.T) {
	files, media := DefaultPolicy("photos"), DefaultPolicy("media")
	for _, c := range []struct {
		name string
		p    Policy
		ago  time.Duration
		want bool
	}{
		{"files within the hour", files, 20 * time.Minute, false},
		{"files next hour", files, 40 * time.Minute, true},
		{"media the same day", media, 5 * time.Hour, false},
		{"media next day", media, 13 * time.Hour, true},
	} {
		if got := c.p.Due(t0.Add(-c.ago), t0); got != c.want {
			t.Errorf("%s: %v", c.name, got)
		}
	}
	if !media.Due(time.Time{}, t0) {
		t.Error("the first one is not due")
	}
	media.Enabled = false
	if media.Due(time.Time{}, t0) {
		t.Error("due though off")
	}
}

func TestExpired(t *testing.T) {
	p := Policy{Enabled: true, Hourly: 3, Daily: 4, Weekly: 2, Protect: 1}
	var ts []time.Time
	for h := range 24 * 30 {
		ts = append(ts, t0.Add(-time.Duration(h)*time.Hour))
	}
	gone := p.Expired(ts, t0)
	if !gone[0].Before(gone[1]) {
		t.Fatal("not oldest first")
	}
	left := map[time.Time]bool{}
	for _, x := range ts {
		left[x] = true
	}
	for _, x := range gone {
		if p.Protected(x, t0) {
			t.Fatalf("%v is protected", x)
		}
		delete(left, x)
	}
	// 24 of the protected day, then the newest of the 2 earlier days that
	// the 4 daily ones still reach, and of the week before.
	if n := len(left); n < 26 || n > 28 {
		t.Fatalf("%d left", n)
	}
	// A clock years ahead, or a NAS long switched off, empties nothing.
	few := ts[:3]
	if gone := (Policy{Daily: 7, Weekly: 4, Protect: 3, Hourly: 24}).Expired(few, t0.AddDate(9, 0, 0)); len(gone) != 0 {
		t.Fatalf("deleted %v", gone)
	}
	if len((Policy{Daily: 1, Protect: 1}).Expired([]time.Time{t0.AddDate(-1, 0, 0)}, t0)) != 0 {
		t.Fatal("the only version was deleted")
	}
}

func TestPolicyCheck(t *testing.T) {
	d := DefaultPolicy("photos")
	if d.Check() != nil || DefaultPolicy("media").Check() != nil {
		t.Fatal("defaults refused")
	}
	for _, bad := range []Policy{{Daily: 0, Protect: 3}, {Daily: 7, Protect: 0}, {Daily: 7, Protect: 3, Hourly: -1}} {
		if bad.Check() == nil {
			t.Errorf("%+v accepted", bad)
		}
	}
	less := d
	less.Protect--
	more := d
	more.Daily++
	if !d.Weakens(less) || d.Weakens(more) {
		t.Fatal("Weakens")
	}
}

func TestBeside(t *testing.T) {
	at := t0
	none := func(string) bool { return false }
	for in, want := range map[string]string{
		"a/report.txt": "a/report (2026-12-20 12-30).txt",
		".bashrc":      ".bashrc (2026-12-20 12-30)",
	} {
		if got := named(in, false, "", at, none); got != want {
			t.Errorf("%q", got)
		}
	}
	// A name of 122 Cyrillic letters (248 bytes) with a date in it is still one.
	long := "a/" + strings.Repeat("ж", 122) + ".txt"
	got := named(long, false, "kept", at, none)
	if n := len(path.Base(got)); n > 255 || n < 252 || !utf8.ValidString(got) || !strings.HasSuffix(got, "ж (kept 2026-12-20 12-30).txt") {
		t.Errorf("%d bytes: %q", n, got)
	}
	if got := named("v1.2", true, "", at, none); got != "v1.2 (2026-12-20 12-30)" {
		t.Errorf("%q", got)
	}
	n := 0
	if got := named("x.md", false, "", at, func(string) bool { n++; return n < 3 }); got != "x (2026-12-20 12-30, 3).md" {
		t.Errorf("%q", got)
	}
}

func TestCleanPath(t *testing.T) {
	for in, want := range map[string]string{"": ".", "/": ".", "../../etc": "etc", "a/./b/../c/": "a/c"} {
		if got, err := cleanPath(in); err != nil || got != want {
			t.Errorf("%q: %q %v", in, got, err)
		}
	}
	if _, err := cleanPath("a\x00b"); err == nil {
		t.Error("NUL accepted")
	}
}

func TestMapACL(t *testing.T) {
	// user::rw-, user:1000:r--, user:1001:rw-, mask, other
	acl := []byte{2, 0, 0, 0,
		1, 0, 6, 0, 255, 255, 255, 255,
		2, 0, 4, 0, 0xe8, 3, 0, 0,
		2, 0, 6, 0, 0xe9, 3, 0, 0,
		0x10, 0, 6, 0, 255, 255, 255, 255,
		0x20, 0, 0, 0, 255, 255, 255, 255}
	got := mapACL(acl, func(u, g int) (int, int) {
		if u == 1000 {
			return 1005, 0
		}
		return 0, 0
	})
	if len(got) != len(acl)-8 || got[16] != 0xed || got[17] != 3 {
		t.Fatalf("%v", got)
	}
}
