// SPDX-License-Identifier: MPL-2.0

package plain

import (
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
	"github.com/DenisHumen/kinolune/distro/console/internal/ui"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
)

func TestMain(m *testing.M) {
	time.Local = time.UTC
	os.Exit(m.Run())
}

// talk answers the questions in order and returns what was printed.
func talk(t *testing.T, api *fake.Server, lang string, answers ...string) string {
	t.Helper()
	var out strings.Builder
	next := func() (string, error) {
		if len(answers) == 0 {
			return "", io.EOF
		}
		s := answers[0]
		answers = answers[1:]
		return s, nil
	}
	m := ui.New(ui.Options{Client: api.Client(), Lang: lang, Still: true, Addr: func() string { return "192.168.1.20" },
		Now: func() time.Time { return time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC) }})
	line := func() (string, error) { s, err := next(); out.WriteString(s + "\n"); return s, err }
	secret := func() (string, error) { s, err := next(); out.WriteString("\n"); return s, err }
	if err := Run(m, IO{Out: &out, Line: line, Secret: secret}); err != nil {
		t.Fatal(err)
	}
	if len(answers) > 0 {
		t.Errorf("not asked for: %q in\n%s", answers, out.String())
	}
	if api.Sessions() != 0 {
		t.Error("the session was left open")
	}
	if strings.ContainsAny(out.String(), "\x1b─│●▲■") {
		t.Errorf("control sequences or frames:\n%s", out.String())
	}
	return out.String()
}

func TestStorage(t *testing.T) {
	for _, lang := range []string{"ru", "en", "uk"} {
		api := fake.New(t).Home()
		out := talk(t, api, lang, fake.User, "wrong", fake.User, fake.Password, "x", "2", "1", "0", "0", "0")
		if strings.Contains(out, fake.Password) {
			t.Error("the password is in the output")
		}
		kittest.Compare(t, filepath.Join("..", "..", "testdata", "golden", "plain-"+lang+".txt"), out)
	}
}

func TestCreatePool(t *testing.T) {
	api := fake.New(t).Home()
	out := talk(t, api, "ru", fake.User, fake.Password, "2",
		"8",           // create
		"1", "2", "4", // disks, next
		"2", "6", // mirror, next
		"1", "archive", // name
		"2", "sdd sdc", // disks
		"3", fake.Password, // password
		"4", "0", "0", "0")
	if !strings.Contains(out, "Создание хранилища archive") || !strings.Contains(out, "Хранилище archive") {
		t.Error(out)
	}
	sent := api.Sent()
	// After it comes the folder of films.
	if last := sent[len(sent)-2]; last.Path != "/storage/pools" || last.Body["name"] != "archive" {
		t.Error(last, out)
	}
}

// The name from the system is offered once.
func TestKnownUser(t *testing.T) {
	api := fake.New(t).Home()
	var out strings.Builder
	answers := []string{"wrong", fake.User, fake.Password, "0"}
	next := func() (string, error) {
		if len(answers) == 0 {
			return "", io.EOF
		}
		s := answers[0]
		answers = answers[1:]
		return s, nil
	}
	m := ui.New(ui.Options{Client: api.Client(), Lang: "en", Still: true})
	if err := Run(m, IO{Out: &out, Line: next, Secret: next, User: "boris"}); err != nil {
		t.Fatal(err)
	}
	if len(answers) > 0 || strings.Count(out.String(), "boris") != 1 {
		t.Error(answers, out.String())
	}
}

func TestDown(t *testing.T) {
	api := fake.New(t).Home()
	api.Down(true)
	if out := talk(t, api, "en", "1", "0"); strings.Count(out, "does not answer") != 2 {
		t.Error(out)
	}
}

// clocked is a talk with a clock: wait is how long each answer takes.
func clocked(t *testing.T, api *fake.Server, ascii bool, timers bool, answers []string, wait map[int]time.Duration) string {
	t.Helper()
	var out strings.Builder
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	i := 0
	next := func() (string, error) {
		if i == len(answers) {
			return "", io.EOF
		}
		now = now.Add(wait[i])
		i++
		return answers[i-1], nil
	}
	m := ui.New(ui.Options{Client: api.Client(), Lang: "en", ASCII: ascii, Still: true, Now: func() time.Time { return now }})
	var expired chan struct{}
	at := IO{Out: &out, Line: next, Secret: next, After: func(time.Duration) <-chan time.Time { return nil }}
	if timers {
		// The timer fires while the answer is still being typed.
		at.After = func(d time.Duration) <-chan time.Time {
			if d <= 0 || d > 10*time.Minute {
				t.Error("waits for", d)
			}
			c := make(chan time.Time, 1)
			if wait[i] >= d {
				expired = make(chan struct{})
				c <- now
			}
			return c
		}
		at.Line = func() (string, error) {
			if expired != nil {
				for api.Sessions() > 0 { // closed without waiting for the line
					time.Sleep(time.Millisecond)
				}
				expired = nil
			}
			return next()
		}
	}
	if err := Run(m, at); err != nil {
		t.Fatal(err)
	}
	return out.String()
}

// Ten minutes without an answer end the session; the late answer does nothing.
func TestIdle(t *testing.T) {
	for _, timers := range []bool{false, true} {
		api := fake.New(t).Home()
		out := clocked(t, api, false, timers, []string{fake.User, fake.Password, "9", "1", fake.User, fake.Password, "0"},
			map[int]time.Duration{2: 9 * time.Minute, 3: 10 * time.Minute})
		if sent := api.Sent(); len(sent) != 0 {
			t.Error("sent", sent)
		}
		if !strings.Contains(out, "The session has ended") || strings.Count(out, "Kinolune OS") < 1 {
			t.Error(out)
		}
		if timers != strings.Contains(out, "Press Enter.") {
			t.Error(out)
		}
	}
}

// Without UTF-8 nothing but ASCII is printed.
func TestASCIIBytes(t *testing.T) {
	const evil = "nas\u045b2J\u045d0;x Архив"
	api := fake.New(t).Home()
	api.Edit("info", func(d map[string]any) { d["hostname"] = evil })
	api.Edit("journal", func(d map[string]any) {
		for _, e := range d["entries"].([]any) {
			e.(map[string]any)["message"] = evil
		}
	})
	out := clocked(t, api, true, false, []string{fake.User, fake.Password, "8", "1", "0", "0", "5", "0", "0"}, nil)
	if !strings.Contains(out, "nas?2J?0;x") {
		t.Error(out)
	}
	for _, b := range []byte(out) {
		if b >= 0x7f {
			t.Fatalf("byte %#x in %q", b, out)
		}
	}
}

// A paragraph is one line: the terminal wraps it, a screen reader does not
// stop in the middle of a sentence.
func TestParagraph(t *testing.T) {
	out := talk(t, fake.New(t).Home(), "ru", fake.User, fake.Password, "2", "1", "0", "0", "0")
	if !strings.Contains(out, "\nНе хватает диска. Файлы целы, но если откажет ещё один, они могут пропасть. Замените диск.\n") {
		t.Error(out)
	}
}
