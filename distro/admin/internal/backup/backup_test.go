// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

func usb() Spec {
	return Spec{Name: "Disk", Kind: KindUSB, Disk: "1234-ABCD", Folder: "nas", Sources: []string{"tank/photos"}, Every: Daily, At: "03:00", Enabled: true}
}

func s3() Spec {
	s := usb()
	s.Kind, s.Disk, s.Folder, s.Endpoint, s.Bucket, s.Prefix = KindS3, "", "", "https://s3.example.com", "my-bucket", "kinolune/nas"
	return s
}

func TestSpecCheck(t *testing.T) {
	if err := usb().Check(); err != nil {
		t.Fatal(err)
	}
	if err := s3().Check(); err != nil {
		t.Fatal(err)
	}
	for name, f := range map[string]func(*Spec){
		"folder up":          func(s *Spec) { s.Folder = "../etc" },
		"no disk":            func(s *Spec) { s.Disk = "" },
		"disk path":          func(s *Spec) { s.Disk = "../sda" },
		"source":             func(s *Spec) { s.Sources = []string{"tank/../../etc"} },
		"others' backups":    func(s *Spec) { s.Sources = []string{"tank/backups"} },
		"no source":          func(s *Spec) { s.Sources = nil },
		"source twice":       func(s *Spec) { s.Sources = []string{"users", "users"} },
		"hour":               func(s *Spec) { s.At = "24:00" },
		"name":               func(s *Spec) { s.Name = "a\nb" },
		"endpoint path":      func(s *Spec) { *s = s3(); s.Endpoint = "https://host/x" },
		"endpoint user":      func(s *Spec) { *s = s3(); s.Endpoint = "https://a:b@host" },
		"endpoint scheme":    func(s *Spec) { *s = s3(); s.Endpoint = "file:///etc" },
		"bucket":             func(s *Spec) { *s = s3(); s.Bucket = "a/b" },
		"prefix up":          func(s *Spec) { *s = s3(); s.Prefix = "a/../b" },
		"prefix like option": func(s *Spec) { *s = s3(); s.Prefix = "-x" },
	} {
		s := usb()
		f(&s)
		if err := s.Check(); !errors.Is(err, ErrInvalid) {
			t.Errorf("%s accepted: %v", name, err)
		}
	}
}

func TestDueAndStale(t *testing.T) {
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.Local)
	at := func(d, h int) time.Time { return time.Date(2026, 12, d, h, 0, 0, 0, time.Local) }
	daily := Target{Spec: usb(), Confirmed: true, Created: at(1, 0)}
	weekly := daily
	weekly.Every = Weekly
	unconfirmed := daily
	unconfirmed.Confirmed = false
	for _, c := range []struct {
		name string
		t    Target
		st   Status
		want bool
	}{
		{"first", daily, Status{}, true},
		{"key not confirmed", unconfirmed, Status{}, false},
		{"done tonight", daily, Status{Started: at(20, 3), Success: at(20, 3)}, false},
		{"NAS was off at three", daily, Status{Started: at(19, 3), Success: at(19, 3)}, true},
		{"running", daily, Status{Running: true, Started: at(18, 3)}, false},
		{"failed an hour ago", daily, Status{Started: at(20, 11), Error: FailNetwork}, false},
		{"failed four hours ago", daily, Status{Started: at(20, 8), Error: FailNetwork}, true},
		{"weekly, two days ago", weekly, Status{Started: at(18, 3), Success: at(18, 3)}, false},
		{"weekly, a week ago", weekly, Status{Started: at(13, 3), Success: at(13, 3)}, true},
	} {
		if got := c.t.Due(c.st, now); got != c.want {
			t.Errorf("%s: %v", c.name, got)
		}
	}
	cloud := daily
	cloud.Kind = KindS3
	if !cloud.Stale(Status{Success: at(16, 3)}, now) || cloud.Stale(Status{Success: at(18, 3)}, now) {
		t.Error("cloud: stale after three days")
	}
	if daily.Stale(Status{Success: at(8, 3)}, now) || !daily.Stale(Status{Success: at(5, 3)}, now) {
		t.Error("disk: stale after two weeks")
	}
	if !daily.Stale(Status{}, now) {
		t.Error("never copied is stale too")
	}
	// Dates written under a clock that was ahead say nothing.
	for _, y := range []int{0, 1, 3} {
		ahead := at(20, 13).AddDate(y, 0, 0)
		for _, st := range []Status{{Started: ahead, Success: ahead}, {Started: ahead, Error: FailNetwork}} {
			if !daily.Due(st, now) || !weekly.Due(st, now) || !daily.Stale(st, now) {
				t.Errorf("%d years ahead: %+v", y, st)
			}
		}
	}
	made := cloud
	made.Created = at(20, 13).AddDate(3, 0, 0)
	if !made.Stale(Status{}, now) {
		t.Error("a target made under a wrong clock is never stale")
	}
	// The first copy takes days: silence for two weeks.
	if cloud.Stale(Status{Running: true, Started: at(10, 3)}, now) || !cloud.Stale(Status{Running: true, Started: at(5, 3)}, now) {
		t.Error("a long first copy")
	}
	// A new recovery key that waits stops nothing.
	renewed := daily
	renewed.Pending = &PendingKey{ID: "x"}
	if !renewed.Due(Status{Started: at(19, 3), Success: at(19, 3)}, now) {
		t.Error("a renewed key switched the backup off")
	}
}

func TestRecoveryKey(t *testing.T) {
	k := newRecoveryKey()
	if len(k) != 34 || strings.Count(k, "-") != 6 {
		t.Fatalf("%q", k)
	}
	typed := strings.ToLower(strings.ReplaceAll(k, "-", " "))
	typed = strings.NewReplacer("o", "0", "i", "1").Replace(typed)
	if got, err := NormalizeKey(typed + "\n"); err != nil || got != k {
		t.Fatalf("%q: %q %v", typed, got, err)
	}
	for _, bad := range []string{"", k[:30], k + "A", strings.Replace(k, "-", "!", 1)} {
		if _, err := NormalizeKey(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

func TestErrorCode(t *testing.T) {
	for want, err := range map[string]error{
		FailFull:    &ResticError{Exit: 1, Text: "write /x: no space left on device"},
		FailAuth:    &ResticError{Exit: 1, Text: "client.PutObject: Access Denied."},
		FailNetwork: &ResticError{Exit: 1, Text: "dial tcp: lookup s3.example.com: no such host"},
		FailDamaged: &ResticError{Exit: 1, Text: "restic repair snapshots --forget; Fatal: repository contains errors"},
		FailMissing: &ResticError{Exit: 10, Text: "repository does not exist"},
		FailKey:     &ResticError{Exit: 12, Text: "wrong password"},
		FailPartial: &ResticError{Exit: 3, Text: "at least one source file could not be read"},
		FailStopped: context.Canceled,
		FailDisk:    failed(FailDisk, "gone"),
		FailOther:   errors.New("x"),
	} {
		if got := ErrorCode(err); got != want {
			t.Errorf("%v: %s, want %s", err, got, want)
		}
	}
}

// Both notices of a failed job carry the code of the reason: the words for a
// person come from it (BUG-970).
func TestNoticeKnowsWhy(t *testing.T) {
	for code, want := range map[string]string{FailNetwork: notify.CodeBackupFailed, FailDamaged: notify.CodeBackupCheckFailed, FailMismatch: notify.CodeBackupCheckFailed} {
		var got notify.Notice
		m := &Manager{Notices: snapshots.Notices{Raise: func(n notify.Notice) { got = n }}}
		m.finish(Target{}, &Status{}, failed(code, "raw words"))
		if got.Code != want || got.Params["reason"] != code {
			t.Errorf("%s: %+v", code, got)
		}
	}
}

func TestOwnerMap(t *testing.T) {
	from := Manifest{Users: map[string]int{"root": 0, "anna": 1000, "gone": 1001}, Groups: map[string]int{"alpha-users": 980}}
	here := Manifest{Users: map[string]int{"root": 0, "boris": 1000, "anna": 1001}, Groups: map[string]int{"alpha-users": 975}}
	f := ownerMap(from, here, 975)
	if u, g := f(1000, 980); u != 1001 || g != 975 {
		t.Fatalf("anna: %d %d", u, g)
	}
	// Number 1001 is Anna here, but in the copy it was somebody else.
	if u, _ := f(1001, 1001); u != 0 {
		t.Fatalf("an unknown user's files went to %d", u)
	}
	if u, g := f(0, 0); u != 0 || g != 0 {
		t.Fatalf("root: %d %d", u, g)
	}
}

// The probe warns about a key that can delete versions and about a bucket
// without them.
func TestS3Probe(t *testing.T) {
	for name, c := range map[string]struct {
		version string
		del     int
		put     int
		want    []string
		code    string
	}{
		"key without deletion of versions": {"v1", 403, 200, []string{WarnHTTP}, ""},
		"key that can":                     {"v1", 204, 200, []string{WarnHTTP, WarnCanDelete}, ""},
		"no versions":                      {"", 204, 200, []string{WarnHTTP, WarnUnversioned}, ""},
		"no access":                        {"", 204, 403, nil, FailAuth},
		"no bucket":                        {"", 204, 404, nil, FailMissing},
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !strings.HasPrefix(r.Header.Get("Authorization"), "AWS4-HMAC-SHA256 Credential=AK/20261220/us-east-1/s3/aws4_request") {
				t.Errorf("%s: %q", name, r.Header.Get("Authorization"))
			}
			if r.Method == http.MethodPut {
				if c.version != "" {
					w.Header().Set("X-Amz-Version-Id", c.version)
				}
				w.WriteHeader(c.put)
			} else if r.URL.Query().Has("versionId") {
				w.WriteHeader(c.del)
			}
		}))
		m := &Manager{Now: func() time.Time { return time.Date(2026, 12, 20, 1, 0, 0, 0, time.UTC) }}
		tg := Target{Spec: s3()}
		tg.Endpoint = srv.URL
		got, err := m.s3probe(context.Background(), tg, Secret{AccessKey: "AK", SecretKey: "SK"})
		srv.Close()
		if !slices.Equal(got, c.want) || (err == nil) != (c.code == "") || err != nil && ErrorCode(err) != c.code {
			t.Errorf("%s: %v %v", name, got, err)
		}
	}
}

// A storage that does not answer is a failure soon, not after restic's
// quarter of an hour; one that refuses is left to restic to word.
func TestS3Reach(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusForbidden) }))
	m, tg := &Manager{}, Target{Spec: s3()}
	tg.Endpoint = srv.URL
	if err := m.s3reach(context.Background(), tg, Secret{AccessKey: "AK", SecretKey: "SK"}); err != nil {
		t.Fatal(err)
	}
	srv.Close()
	if testing.Short() {
		return
	}
	start := time.Now()
	if err := m.s3reach(context.Background(), tg, Secret{AccessKey: "AK", SecretKey: "SK"}); ErrorCode(err) != FailNetwork {
		t.Fatalf("%v", err)
	}
	if d := time.Since(start); d > time.Minute {
		t.Fatalf("took %v", d)
	}
}
