// SPDX-License-Identifier: MPL-2.0

package notify

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"io"
	"log/slog"
	"mime"
	"net"
	"net/http"
	"net/http/httptest"
	"net/mail"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// post is a mail service on 127.0.0.1 with the certificate of httptest.
type post struct {
	ln      net.Listener
	conf    *tls.Config
	roots   *x509.CertPool
	plain   bool   // no STARTTLS
	atOnce  bool   // TLS from the first byte, as on port 465
	auth    string // ways to sign in
	refuses bool
	mu      sync.Mutex
	letters []string
	open    bool // a password came without TLS
	tries   int
}

func newPost(t *testing.T) *post {
	t.Helper()
	web := httptest.NewTLSServer(nil)
	t.Cleanup(web.Close)
	p := &post{conf: &tls.Config{Certificates: web.TLS.Certificates}, roots: x509.NewCertPool(), auth: "PLAIN LOGIN"}
	p.roots.AddCert(web.Certificate())
	var err error
	if p.ln, err = net.Listen("tcp", "127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { p.ln.Close() })
	go func() {
		for {
			c, err := p.ln.Accept()
			if err != nil {
				return
			}
			go p.serve(c)
		}
	}()
	return p
}

func (p *post) box() *Mail {
	_, port, _ := net.SplitHostPort(p.ln.Addr().String())
	n, _ := strconv.Atoi(port)
	return &Mail{To: "anna@example.com", Host: "127.0.0.1", Port: n, User: "box@example.com", Password: "app-pass"}
}

func (p *post) serve(c net.Conn) {
	defer c.Close()
	p.mu.Lock()
	plain, atOnce, auth, refuses := p.plain, p.atOnce, p.auth, p.refuses
	p.mu.Unlock()
	r, safe := bufio.NewReader(c), false
	say := func(s string) { fmt.Fprintf(c, "%s\r\n", s) }
	line := func() string { s, _ := r.ReadString('\n'); return strings.TrimRight(s, "\r\n") }
	signed := func(user, pass string) {
		p.mu.Lock()
		p.tries++
		p.open = p.open || !safe
		p.mu.Unlock()
		if user == "box@example.com" && pass == "app-pass" {
			say("235 ok")
		} else {
			say("535 5.7.8 no")
		}
	}
	un := func(s string) string { b, _ := base64.StdEncoding.DecodeString(s); return string(b) }
	if atOnce {
		t := tls.Server(c, p.conf)
		if t.Handshake() != nil {
			return
		}
		c, r, safe = t, bufio.NewReader(t), true
	}
	say("220 hello")
	for {
		cmd := line()
		switch word := strings.ToUpper(strings.SplitN(cmd, " ", 2)[0]); word {
		case "":
			return
		case "EHLO":
			say("250-hi")
			if !plain && !safe {
				say("250-STARTTLS")
			}
			say("250 AUTH " + auth)
		case "STARTTLS":
			say("220 go")
			t := tls.Server(c, p.conf)
			if t.Handshake() != nil {
				return
			}
			c, r, safe = t, bufio.NewReader(t), true
		case "AUTH":
			f := strings.Fields(cmd)
			if f[1] == "LOGIN" {
				say("334 " + base64.StdEncoding.EncodeToString([]byte("Username:")))
				u := un(line())
				say("334 " + base64.StdEncoding.EncodeToString([]byte("Password:")))
				signed(u, un(line()))
				continue
			}
			x := strings.Split(un(f[2]), "\x00")
			signed(x[1], x[2])
		case "RCPT":
			if refuses {
				say("550 no such box")
				continue
			}
			say("250 ok")
		case "DATA":
			say("354 go")
			var b strings.Builder
			for l := line(); l != "."; l = line() {
				b.WriteString(l + "\r\n")
			}
			p.mu.Lock()
			p.letters = append(p.letters, b.String())
			p.mu.Unlock()
			say("250 ok")
		case "QUIT":
			say("221 bye")
			return
		default:
			say("250 ok")
		}
	}
}

// set changes p for the connections to come.
func (p *post) set(f func()) { p.mu.Lock(); defer p.mu.Unlock(); f() }

func read(t *testing.T, letter string) (subject, body string) {
	t.Helper()
	m, err := mail.ReadMessage(strings.NewReader(letter))
	if err != nil {
		t.Fatal(err)
	}
	subject, err = new(mime.WordDecoder).DecodeHeader(m.Header.Get("Subject"))
	if err != nil {
		t.Fatal(err)
	}
	b, err := io.ReadAll(base64.NewDecoder(base64.StdEncoding, m.Body))
	if err != nil {
		t.Fatal(err)
	}
	return subject, string(b)
}

func TestLetter(t *testing.T) {
	for _, auth := range []string{"PLAIN LOGIN", "LOGIN"} {
		p := newPost(t)
		p.set(func() { p.auth = auth })
		out := Out{Roots: p.roots}
		if err := out.Test(t.Context(), Settings{Mail: p.box()}, ByMail, "ru", "nas"); err != nil {
			t.Fatal(auth, err)
		}
		s, b := read(t, p.letters[0])
		if s != "Проверочное уведомление" || !strings.Contains(b, "Сервер nas") || p.open {
			t.Errorf("%q %q", s, b)
		}
		m := p.box()
		m.Password = "other"
		if err := out.Letter(t.Context(), *m, "x", "y", "nas"); Reason(err) != "auth" {
			t.Error(err)
		}
		p.set(func() { p.refuses = true })
		if err := out.Letter(t.Context(), *p.box(), "x", "y", "nas"); Reason(err) != "address" {
			t.Error(err)
		}
	}
	s := newPost(t)
	s.set(func() { s.atOnce = true })
	if err := (Out{Roots: s.roots}).deliver(t.Context(), *s.box(), true, "x", "y", "nas"); err != nil || len(s.letters) != 1 || s.open {
		t.Error(err, len(s.letters))
	}
	if err := (Out{}).deliver(t.Context(), *s.box(), true, "x", "y", "nas"); Reason(err) != "tls" {
		t.Error(err)
	}
	// Never a password in the open, nor to somebody with a strange certificate.
	p := newPost(t)
	if err := (Out{}).Letter(t.Context(), *p.box(), "x", "y", "nas"); Reason(err) != "tls" {
		t.Error(err)
	}
	p.set(func() { p.plain = true })
	if err := (Out{Roots: p.roots}).Letter(t.Context(), *p.box(), "x", "y", "nas"); Reason(err) != "tls" || p.tries != 0 {
		t.Error(err, p.tries)
	}
	p.ln.Close()
	if err := (Out{}).Letter(t.Context(), *p.box(), "x", "y", "nas"); Reason(err) != "connect" {
		t.Error(err)
	}
}

func TestSettingsCheck(t *testing.T) {
	ok := Mail{To: "a@b.c", Host: "smtp.b.c", Port: 465, User: "a@b.c", Password: "x"}
	with := func(f func(*Mail)) *Mail { m := ok; f(&m); return &m }
	for want, all := range map[string][]Settings{
		"":              {{}, {Mail: &ok, Ntfy: "https://ntfy.sh/topic", Quiet: &Quiet{"23:00", "08:00"}, Off: []string{AboutPower}}, {Ntfy: "http://192.168.1.5:8080/t"}, {Ntfy: "http://nas.local/t"}},
		"mail_to":       {{Mail: with(func(m *Mail) { m.To = "a@b.c\r\nBcc: x@y.z" })}, {Mail: with(func(m *Mail) { m.To = "Anna <a@b.c>" })}},
		"mail_host":     {{Mail: with(func(m *Mail) { m.Host = "a b" })}, {Mail: with(func(m *Mail) { m.Port = 0 })}},
		"mail_password": {{Mail: with(func(m *Mail) { m.Password = "" })}},
		"ntfy":          {{Ntfy: "http://ntfy.sh/topic"}, {Ntfy: "https://ntfy.sh/"}, {Ntfy: "file:///etc/shadow"}},
		"quiet":         {{Quiet: &Quiet{"23:00", "23:00"}}, {Quiet: &Quiet{"25:00", "08:00"}}},
		"topic":         {{Off: []string{AboutDisks}}},
	} {
		for _, s := range all {
			if err := s.Check(); want == "" && err != nil || want != "" && (err == nil || err.Error() != want) {
				t.Errorf("%+v: %v, not %q", s, err, want)
			}
		}
	}
}

func TestAbout(t *testing.T) {
	for code, want := range map[string]string{CodeSpaceLow: AboutSpace, CodeUPSBattery: AboutPower, CodeBackupFailed: AboutCopies, CodeRAIDDegraded: AboutDisks, "what_is_this": AboutDisks} {
		if got := About(code); got != want {
			t.Errorf("%s: %s", code, got)
		}
	}
}

func TestSender(t *testing.T) {
	p := newPost(t)
	var ntfy []string
	web := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		s, _ := new(mime.WordDecoder).DecodeHeader(r.Header.Get("Title"))
		ntfy = append(ntfy, s)
	}))
	defer web.Close()
	dir := t.TempDir()
	now := time.Date(2027, 1, 1, 21, 0, 0, 0, time.Local)
	clock := func() time.Time { return now }
	store := &Store{Dir: dir, Now: clock}
	s := &Sender{Store: store, Settings: dir + "/notify.json", Sent: dir + "/sent.json", Language: "en", Host: "nas", Out: Out{Roots: p.roots}, Now: clock, Log: slog.New(slog.DiscardHandler)}
	set := func(more string) {
		m := p.box()
		if err := os.WriteFile(s.Settings, fmt.Appendf(nil, `{"ntfy_url":%q,"ntfy_since":"2027-01-01T00:00:00Z","mail":{"to":%q,"host":%q,"port":%d,"user":%q,"password":%q}%s}`,
			web.URL+"/t", m.To, m.Host, m.Port, m.User, m.Password, more), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	add := func(key, code, level string) {
		t.Helper()
		if _, _, err := store.Add(Notice{Key: key, Code: code, Level: level, Params: map[string]string{"array": key, "name": key, "path": key}}); err != nil {
			t.Fatal(err)
		}
	}
	// step sends, and tells how many letters and posts came.
	step := func(letters, posts int) {
		t.Helper()
		l, n := len(p.letters), len(ntfy)
		if err := s.Send(context.Background()); err != nil {
			t.Fatal(err)
		}
		if len(p.letters)-l != letters || len(ntfy)-n != posts {
			t.Fatalf("%d letters and %d posts, not %d and %d", len(p.letters)-l, len(ntfy)-n, letters, posts)
		}
	}

	add("a", CodeRAIDDegraded, Critical)
	step(0, 0) // nobody has set it up
	set("")
	step(1, 1)
	step(0, 0)
	now = now.Add(time.Hour)
	add("a", CodeRAIDDegraded, Critical) // the same trouble
	step(0, 0)
	add("b", CodeBackupFailed, Warning)
	add("c", CodeSpaceLow, Warning)
	step(1, 2)
	if sub, body := read(t, p.letters[1]); !strings.HasSuffix(sub, "(+1)") || strings.Count(body, "\r\n\r\n") < 2 {
		t.Errorf("%q %q", sub, body)
	}
	now = now.Add(time.Minute)
	add("c", CodeSpaceLow, Critical) // worse
	step(1, 1)

	// At night only what is wrong with the files; the rest in the morning.
	set(`,"quiet":{"from":"23:00","to":"08:00"},"off":["power"]`)
	now = now.Add(2 * time.Hour)
	add("d", CodeBackupStale, Warning)
	add("e", CodeUPSBattery, Warning)
	step(0, 0)
	add("f", CodeRAIDFailed, Warning)
	step(1, 1)
	now = now.Add(9 * time.Hour)
	step(1, 1)

	// A wrong password is not tried every five minutes.
	p.mu.Lock()
	p.tries = 0
	p.mu.Unlock()
	good, _ := os.ReadFile(s.Settings)
	_ = os.WriteFile(s.Settings, []byte(strings.Replace(string(good), "app-pass", "wrong", 1)), 0o600)
	add("g", CodeRAIDFailed, Critical)
	step(0, 1)
	for range 12 * 6 {
		now = now.Add(5 * time.Minute)
		_ = s.Send(context.Background())
	}
	if p.tries < 3 || p.tries > 8 || Deliveries(s.Sent)[ByMail].Error != "auth" {
		t.Errorf("%d tries, %+v", p.tries, Deliveries(s.Sent)[ByMail])
	}
	_ = os.WriteFile(s.Settings, good, 0o600)
	if err := Forget(s.Sent, ByMail); err != nil {
		t.Fatal(err)
	}
	step(1, 0)
	if d := Deliveries(s.Sent)[ByMail]; d.Error != "" || !d.Last.Equal(now) {
		t.Errorf("%+v", d)
	}
	if fi, _ := os.Stat(s.Sent); fi.Mode().Perm() != 0o600 || filepath.Dir(s.Sent) != dir {
		t.Error(fi.Mode())
	}
}

func TestForApp(t *testing.T) {
	at := time.Date(2027, 1, 2, 2, 0, 0, 0, time.Local)
	alarm := at.Add(-time.Hour)
	list := []Notice{
		{ID: "read", Code: CodeRAIDFailed, Level: Critical, Alarm: alarm, Read: true, Params: map[string]string{"array": "media"}},
		{ID: "disk", Code: CodeRAIDDegraded, Level: Critical, Alarm: alarm, Params: map[string]string{"array": "media"}},
		{ID: "old", Code: CodeRAIDDegraded, Level: Warning, First: alarm},
		{ID: "space", Code: CodeSpaceLow, Level: Warning, Alarm: alarm, Params: map[string]string{"path": "/", "percent": "91", "free": "1000"}},
		{ID: "power", Code: CodeUPSBack, Level: Info, Alarm: alarm},
	}
	ids := func(s Settings, at time.Time) (out string) {
		for _, n := range s.App(list, at) {
			out += n.ID + " "
		}
		return out
	}
	night := Settings{Off: []string{AboutPower}, Quiet: &Quiet{From: "23:00", To: "08:00"}}
	if got := ids(Settings{}, at); got != "disk old space power " {
		t.Error(got)
	}
	if got := ids(night, at); got != "disk old " {
		t.Error("at night:", got)
	}
	if got := ids(night, at.Add(8*time.Hour)); got != "disk old space " {
		t.Error("in the morning:", got)
	}
	n := Settings{}.App(list, at)[0]
	if n.At != alarm.UnixMilli() || n.Level != Critical || len(n.Texts) != len(texts) {
		t.Errorf("%+v", n)
	}
	for lang, w := range n.Texts {
		if w.Title == "" || strings.Contains(w.Title+w.Body, "{") {
			t.Errorf("%s: %+v", lang, w)
		}
	}
	if (Settings{}).App(nil, at) == nil {
		t.Error("no notices are an empty list, not null")
	}
}
