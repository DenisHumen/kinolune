// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

func TestStoreAddsCountsResolves(t *testing.T) {
	now := time.Unix(1000, 0)
	s := &Store{Dir: t.TempDir(), Now: func() time.Time { return now }}
	a, fresh, err := s.Add(Notice{Key: "raid:md127", Code: CodeRAIDDegraded, Level: Warning})
	if err != nil || !fresh || a.Count != 1 {
		t.Fatalf("%+v %v %v", a, fresh, err)
	}
	if err := s.MarkRead(a.ID); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Minute)
	b, fresh, _ := s.Add(Notice{Key: "raid:md127", Code: CodeRAIDFailed, Level: Critical})
	if !fresh || b.ID != a.ID || b.Count != 2 || b.Read || b.Level != Critical || b.Code != CodeRAIDFailed {
		t.Fatalf("raised: %+v fresh %v", b, fresh)
	}
	// The same again: counted, not sent out again.
	if _, fresh, _ := s.Add(Notice{Key: "raid:md127", Code: CodeRAIDFailed, Level: Warning}); fresh {
		t.Fatal("a repeat is not news")
	}
	if l, _ := s.List(); len(l) != 1 || l[0].Level != Critical {
		t.Fatalf("level went down: %+v", l)
	}
	if err := s.Resolve("raid:md127"); err != nil {
		t.Fatal(err)
	}
	if l, _ := s.List(); len(l) != 0 {
		t.Fatalf("resolved: %+v", l)
	}
	if s.MarkRead("nope") == nil {
		t.Fatal("unknown id accepted")
	}
}

// BUG-876: the checks resolve what is not there every few minutes. The file
// must stay as it is: a path unit starts a program at every write.
func TestResolveWritesOnlyWhenSomethingGoes(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	if _, _, err := s.Add(Notice{Key: "raid:media", Code: CodeRAIDDegraded}); err != nil {
		t.Fatal(err)
	}
	stat := func() os.FileInfo {
		fi, err := os.Stat(s.path())
		if err != nil {
			t.Fatal(err)
		}
		return fi
	}
	before := stat() // every write makes a new file
	if err := s.Resolve("change:media"); err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, stat()) {
		t.Fatal("written although nothing was resolved")
	}
	if err := s.Resolve("raid:media"); err != nil {
		t.Fatal(err)
	}
	if l, _ := s.List(); len(l) != 0 {
		t.Fatalf("the last notice stays: %+v", l)
	}
	before = stat()
	if err := s.Resolve("raid:media"); err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, stat()) {
		t.Fatal("an empty list is written again")
	}
}

func TestStoreKeepsMax(t *testing.T) {
	s := &Store{Dir: t.TempDir(), Max: 3}
	for _, k := range []string{"a", "b", "c", "d"} {
		if _, _, err := s.Add(Notice{Key: k, Code: CodeSMART}); err != nil {
			t.Fatal(err)
		}
	}
	l, _ := s.List()
	if len(l) != 3 {
		t.Fatalf("%d kept", len(l))
	}
}

func TestMdadmEvents(t *testing.T) {
	n, _, ok := FromMdadm("Fail", "/dev/md/media", "/dev/sdb")
	if !ok || n.Code != CodeRAIDFailed || n.Level != Critical || n.Params["disk"] != "/dev/sdb" || n.Key != "raid:media" {
		t.Fatalf("%+v", n)
	}
	n, resolve, ok := FromMdadm("RebuildFinished", "/dev/md/media", "")
	if !ok || n.Code != CodeRAIDRebuilt || resolve != "raid:media" {
		t.Fatalf("%+v %s", n, resolve)
	}
	if _, _, ok := FromMdadm("NewArray", "/dev/md/media", ""); ok {
		t.Fatal("NewArray is not news")
	}
	if n, _, ok := FromMdadm("SparesMissing", "/dev/md/media", ""); ok {
		t.Fatalf("pools have no spares: %+v", n)
	}
}

func TestSmartd(t *testing.T) {
	env := map[string]string{"SMARTD_DEVICE": "/dev/sdc", "SMARTD_FAILTYPE": "Health", "SMARTD_MESSAGE": "FAILURE PREDICTION"}
	n, ok := FromSmartd(func(k string) string { return env[k] })
	if !ok || n.Level != Critical || n.Params["message"] != "FAILURE PREDICTION" {
		t.Fatalf("%+v", n)
	}
	env["SMARTD_FAILTYPE"] = "EmailTest"
	if _, ok := FromSmartd(func(k string) string { return env[k] }); ok {
		t.Fatal("test mail is not a notice")
	}
}

func TestSpace(t *testing.T) {
	if n, _, _ := FromSpace("/var/srv/pools/media", 0.9, 5e11); n.Code != CodeSpaceLow || n.Params["percent"] != "90" || n.Params["free"] != "500.0 GB" || n.Params["free_bytes"] != "500000000000" {
		t.Fatalf("%+v", n)
	}
	for lang, want := range map[string]string{"ru": "свободно 1,5 ТБ.", "uk": "вільно 1,5 ТБ.", "en": "1.5 TB free."} {
		n, _, _ := FromSpace("/var/srv/pools/media", 0.9, 15e11)
		if _, body := Text(n, lang); !strings.Contains(body, want) {
			t.Errorf("%s: %q", lang, body)
		}
	}
	n, _, _ := FromSpace("/var/srv/pools/media", 0.9, 5e11)
	if _, body := Text(n, "ru"); !strings.Contains(body, "свободно 500 ГБ.") {
		t.Errorf("%q", body)
	}
	if n, _, _ := FromSpace("/", 0.97, 1e9); n.Level != Critical {
		t.Fatalf("%+v", n)
	}
	if _, resolve, _ := FromSpace("/", 0.5, 1e12); resolve != "space:/" {
		t.Fatal("room again resolves")
	}
}

// A phone, a letter and a messenger say why in the person's language, without
// the English of the programs (BUG-970).
func TestReasonsInWords(t *testing.T) {
	raw := "restic: subprocess ssh: Connection to host closed by remote host"
	for _, code := range []string{CodeBackupFailed, CodeBackupCheckFailed, CodeRestoreFailed, CodeArchiveFailed, CodeSnapshotFailed, CodeSMART} {
		for lang := range texts {
			for reason := range whys["en"] {
				_, body := Text(Notice{Code: code, Params: map[string]string{"name": "x", "pool": "x", "reason": reason, "error": raw, "message": raw}}, lang)
				if strings.Contains(body, "restic") || strings.Contains(body, "{") || code != CodeSMART && !strings.HasSuffix(body, whys[lang][reason]+".") {
					t.Errorf("%s %s %s: %q", code, lang, reason, body)
				}
			}
		}
	}
	for said, want := range map[string]string{
		"btrfs: exit status 1: ERROR: cannot snapshot: No space left on device": "закончилось место",
		"snapraid sync: signal: terminated":                                     "работа прервалась",
		"exit status 1":                                                         "неизвестна, подробности в веб-управлении",
	} {
		if _, body := Text(Notice{Code: CodeSnapshotFailed, Params: map[string]string{"pool": "media", "error": said}}, "ru"); !strings.Contains(body, want) || strings.Contains(body, "exit status") {
			t.Errorf("%s: %q", said, body)
		}
	}
	for lang, list := range whys {
		if len(list) != len(whys["en"]) {
			t.Errorf("%s: %d reasons", lang, len(list))
		}
	}
}

// A notice that came without a code of the reason gets one: the web control
// makes its own words of it (BUG-970).
func TestStoreKnowsWhy(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	for said, want := range map[string]string{"ERROR: cannot snapshot: No space left on device": "full", "exit status 1": "other"} {
		given := map[string]string{"pool": "media", "error": said}
		n, _, err := s.Add(Notice{Key: said, Code: CodeSnapshotFailed, Params: given})
		if err != nil || n.Params["reason"] != want || n.Params["pool"] != "media" || given["reason"] != "" {
			t.Errorf("%s: %+v %v", said, n, err)
		}
	}
	if n, _, _ := s.Add(Notice{Key: "x", Code: CodeBackupFailed, Params: map[string]string{"reason": "network"}}); n.Params["reason"] != "network" {
		t.Errorf("%+v", n)
	}
}

func TestTextAndNtfy(t *testing.T) {
	n := Notice{Code: CodeRAIDFailed, Level: Critical, Params: map[string]string{"array": "media", "disk": "/dev/sdb"}}
	title, body := Text(n, "ru")
	if title != "Отказал диск пула media" || !strings.Contains(body, "/dev/sdb") {
		t.Fatalf("%q %q", title, body)
	}
	var got http.Header
	var payload string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r.Header
		b := new(strings.Builder)
		_, _ = strings.NewReader("").WriteTo(b)
		buf := make([]byte, 1024)
		k, _ := r.Body.Read(buf)
		payload = string(buf[:k])
	}))
	defer srv.Close()
	if err := (Out{}).Ntfy(context.Background(), srv.URL, n, "en"); err != nil {
		t.Fatal(err)
	}
	if got.Get("Title") != "A disk of pool media failed" || got.Get("Priority") != "urgent" || !strings.Contains(payload, "/dev/sdb") {
		t.Fatalf("%v %q", got, payload)
	}
}
