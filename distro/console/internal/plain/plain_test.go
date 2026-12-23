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
		"2", "5", // mirror, next
		"1", "archive", // name
		"2", "sdd sdc", // disks
		"3", fake.Password, // password
		"4", "0", "0", "0")
	if !strings.Contains(out, "Создаю хранилище archive") || !strings.Contains(out, "Хранилище archive") {
		t.Error(out)
	}
	sent := api.Sent()
	if last := sent[len(sent)-1]; last.Path != "/storage/pools" || last.Body["name"] != "archive" {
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
