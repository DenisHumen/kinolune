// SPDX-License-Identifier: MPL-2.0

package rollout

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestBlake2b512KnownAnswers(t *testing.T) {
	long := make([]byte, 0, 768)
	for range 3 {
		for i := range 256 {
			long = append(long, byte(i))
		}
	}
	for _, c := range []struct {
		in   []byte
		want string
	}{
		// RFC 7693 Appendix A.
		{[]byte("abc"), "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923"},
		// Python's hashlib.blake2b: several blocks, the last one full.
		{long, "323e97a7a859ee63c9013debb0ca995811e73117a2f574723416e596ebc184e37a59b66d2f597df4a7c1b0d1d41a1a7f28774f46a6864d56c57b9d6c5f7302fb"},
		{nil, "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce"},
	} {
		got := blake2b512(c.in)
		if hex.EncodeToString(got[:]) != c.want {
			t.Errorf("blake2b512(%d bytes) = %x", len(c.in), got)
		}
	}
}

func read(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile("testdata/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func key(t *testing.T, name string) PublicKey {
	t.Helper()
	k, err := ParsePublicKey(string(read(t, name)))
	if err != nil {
		t.Fatal(err)
	}
	return k
}

// Signatures made by minisign itself verify; anything changed does not.
func TestVerifyMinisignSignatures(t *testing.T) {
	keys := []PublicKey{key(t, "test.pub")}
	if c, err := Verify(read(t, "stable.json"), read(t, "stable.json.minisig"), keys); err != nil || c != "kinolune test" {
		t.Fatalf("prehashed: %q %v", c, err)
	}
	if _, err := Verify(read(t, "legacy.json"), read(t, "legacy.json.minisig"), keys); err != nil {
		t.Fatalf("legacy: %v", err)
	}
	changed := []byte(strings.Replace(string(read(t, "stable.json")), `"percent":30`, `"percent":100`, 1))
	if _, err := Verify(changed, read(t, "stable.json.minisig"), keys); !errors.Is(err, ErrBadSignature) {
		t.Fatalf("changed manifest: %v", err)
	}
	sig := strings.Replace(string(read(t, "stable.json.minisig")), "kinolune test", "kinolune tost", 1)
	if _, err := Verify(read(t, "stable.json"), []byte(sig), keys); !errors.Is(err, ErrBadSignature) {
		t.Fatalf("changed trusted comment: %v", err)
	}
	if _, err := Verify(read(t, "stable.json"), read(t, "other.json.minisig"), keys); !errors.Is(err, ErrBadSignature) {
		t.Fatalf("another key: %v", err)
	}
	both := append(keys, key(t, "other.pub"))
	if _, err := Verify(read(t, "stable.json"), read(t, "other.json.minisig"), both); err != nil {
		t.Fatalf("a second trusted key: %v", err)
	}
}

func TestCohortIsStableAndSpread(t *testing.T) {
	if Cohort("abc", "sha256:1") != Cohort("abc\n", "sha256:1") {
		t.Fatal("cohort depends on the trailing newline of machine-id")
	}
	seen := map[int]int{}
	moved := 0
	for i := range 1000 {
		id := fmt.Sprintf("%032x", i)
		c := Cohort(id, "sha256:1")
		seen[c/10]++
		if c != Cohort(id, "sha256:2") {
			moved++
		}
	}
	for b := range 10 {
		if seen[b] < 60 || seen[b] > 140 {
			t.Fatalf("cohorts not spread: %v", seen)
		}
	}
	if moved < 900 {
		t.Fatalf("a new release should pick new early devices, %d of 1000 moved", moved)
	}
}

func manifest(percent int, halt bool) *Manifest {
	return &Manifest{Version: 1, Channel: "stable", Digest: "sha256:new", Percent: percent, Halt: halt, IssuedAt: time.Unix(1, 0)}
}

// A device whose id falls outside the released share does not update; one
// inside does; halt stops everyone; another digest is not released.
func TestDecide(t *testing.T) {
	var in, out string
	for i := 0; in == "" || out == ""; i++ {
		id := fmt.Sprintf("device-%d", i)
		if Cohort(id, "sha256:new") < 20 {
			in = id
		} else {
			out = id
		}
	}
	m := manifest(20, false)
	if d := m.Decide(in, "sha256:new"); !d.Allowed {
		t.Fatalf("in the cohort: %+v", d)
	}
	if d := m.Decide(out, "sha256:new"); d.Allowed || d.Reason != ReasonCohort {
		t.Fatalf("outside the cohort: %+v", d)
	}
	if d := m.Decide(in, "sha256:other"); d.Allowed || d.Reason != ReasonNotReleased {
		t.Fatalf("another digest: %+v", d)
	}
	if d := manifest(100, true).Decide(in, "sha256:new"); d.Allowed || d.Reason != ReasonHalted {
		t.Fatalf("halt: %+v", d)
	}
	if d := manifest(0, false).Decide(in, "sha256:new"); d.Allowed {
		t.Fatalf("0%%: %+v", d)
	}
	if d := manifest(100, false).Decide(out, "sha256:new"); !d.Allowed {
		t.Fatalf("100%%: %+v", d)
	}
}

// DIST-036: the release notes and size go with the released image only.
func TestDecideCarriesNotesOfTheReleasedImage(t *testing.T) {
	m, err := Parse([]byte(`{"version":1,"channel":"stable","digest":"sha256:new","percent":100,
		"issued_at":"2026-12-18T10:00:00Z","size":734003200,"notes":{"ru":"Быстрее сканирование","en":"Faster scans"}}`))
	if err != nil {
		t.Fatal(err)
	}
	d := m.Decide("device", "sha256:new")
	if d.Size != 734003200 || d.Notes["ru"] != "Быстрее сканирование" || d.Notes["en"] != "Faster scans" {
		t.Fatalf("released image: %+v", d)
	}
	if d := m.Decide("device", "sha256:other"); d.Notes != nil || d.Size != 0 {
		t.Fatalf("another image got the notes: %+v", d)
	}
}

// signedServer serves the test manifest and its signature; body can be
// changed between requests.
type signedServer struct {
	mu   sync.Mutex
	body []byte
	sig  []byte
	hits int
}

func (s *signedServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.hits++
	switch r.URL.Path {
	case "/channels/stable.json":
		w.Write(s.body)
	case "/channels/stable.json.minisig":
		w.Write(s.sig)
	default:
		http.NotFound(w, r)
	}
}

func TestSourceFetchesVerifiesAndCaches(t *testing.T) {
	srv := &signedServer{body: read(t, "stable.json"), sig: read(t, "stable.json.minisig")}
	ts := httptest.NewServer(srv)
	defer ts.Close()
	now := time.Unix(1000, 0)
	s := &Source{URL: ts.URL + "/channels/{channel}.json", Keys: []PublicKey{key(t, "test.pub")},
		MachineID: "m", Now: func() time.Time { return now }}
	ctx := context.Background()
	m, err := s.Manifest(ctx, "stable")
	if err != nil || m.Percent != 30 || m.OSVersion != "45.20261218.1" {
		t.Fatalf("%+v %v", m, err)
	}
	if _, err := s.Manifest(ctx, "stable"); err != nil || srv.hits != 2 {
		t.Fatalf("cached: hits %d, %v", srv.hits, err)
	}
	// Another channel's URL serves nothing: no manifest, no update.
	if d := s.Decide(ctx, "beta", m.Digest); d.Allowed || d.Reason != ReasonNoManifest {
		t.Fatalf("no manifest: %+v", d)
	}
	// A tampered manifest after the cache expires is refused, the update
	// with it.
	now = now.Add(time.Hour)
	srv.mu.Lock()
	srv.body = []byte(strings.Replace(string(srv.body), `"percent":30`, `"percent":100`, 1))
	srv.mu.Unlock()
	if d := s.Decide(ctx, "stable", m.Digest); d.Allowed || d.Reason != ReasonNoManifest || !strings.Contains(d.Error, "signature") {
		t.Fatalf("tampered: %+v", d)
	}
}

// A manifest signed for beta is not taken for stable.
func TestSourceChecksTheChannel(t *testing.T) {
	srv := &signedServer{body: read(t, "stable.json"), sig: read(t, "stable.json.minisig")}
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.URL.Path = strings.Replace(r.URL.Path, "beta", "stable", 1)
		srv.ServeHTTP(w, r)
	}))
	defer ts.Close()
	s := &Source{URL: ts.URL + "/channels/{channel}.json", Keys: []PublicKey{key(t, "test.pub")}}
	if _, err := s.Manifest(context.Background(), "beta"); err == nil || !strings.Contains(err.Error(), "channel") {
		t.Fatalf("stable manifest served as beta: %v", err)
	}
}

func TestParseRejectsBadManifests(t *testing.T) {
	for _, body := range []string{
		`{"version":2,"channel":"stable","digest":"sha256:1","percent":1,"issued_at":"2026-12-18T10:00:00Z"}`,
		`{"version":1,"digest":"sha256:1","percent":1,"issued_at":"2026-12-18T10:00:00Z"}`,
		`{"version":1,"channel":"stable","digest":"md5:1","percent":1,"issued_at":"2026-12-18T10:00:00Z"}`,
		`{"version":1,"channel":"stable","digest":"sha256:1","percent":101,"issued_at":"2026-12-18T10:00:00Z"}`,
		`{"version":1,"channel":"stable","digest":"sha256:1","percent":1}`,
		`{"version":1,"channel":"stable","digest":"sha256:1","percent":1,"issued_at":"2026-12-18T10:00:00Z","size":-1}`,
		`{"version":1,"channel":"stable","digest":"sha256:1","percent":1,"issued_at":"2026-12-18T10:00:00Z","notes":{"ru":"` + strings.Repeat("x", 9000) + `"}}`,
	} {
		if _, err := Parse([]byte(body)); err == nil {
			t.Errorf("accepted %s", body)
		}
	}
	// A halt needs no digest.
	if _, err := Parse([]byte(`{"version":1,"channel":"stable","halt":true,"percent":0,"issued_at":"2026-12-18T10:00:00Z"}`)); err != nil {
		t.Fatal(err)
	}
}
