// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"os"
	"regexp"
	"strings"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/fake"
	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
)

func TestMain(m *testing.M) {
	time.Local = time.UTC
	os.Exit(m.Run())
}

// app drives the program without a terminal: every command runs at once.
type app struct {
	*Model
	t   *testing.T
	api *fake.Server
	now time.Time
	// left tells that the program ended.
	left bool
}

func start(t *testing.T, api *fake.Server, set ...func(*Options)) *app {
	a := &app{t: t, api: api, now: time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)}
	o := Options{Client: api.Client(), Lang: "ru", User: fake.User, Still: true, Now: func() time.Time { return a.now },
		Addr: func() string { return "192.168.1.20" }}
	for _, f := range set {
		f(&o)
	}
	a.Model = New(o)
	a.run(a.Init())
	return a
}

// home is start and the log-in.
func home(t *testing.T, api *fake.Server, set ...func(*Options)) *app {
	a := start(t, api, set...)
	a.keys("="+fake.Password, "enter")
	if a.login != nil {
		t.Fatal("log-in failed:\n" + a.View())
	}
	return a
}

func (a *app) run(cmd tea.Cmd) {
	if cmd == nil {
		return
	}
	switch msg := cmd().(type) {
	case nil:
	case tea.BatchMsg:
		for _, c := range msg {
			a.run(c)
		}
	case tea.QuitMsg:
		a.left = true
	default:
		a.run(a.send(msg))
	}
}

func (a *app) send(msg tea.Msg) tea.Cmd {
	_, cmd := a.Update(msg)
	return cmd
}

func (a *app) keys(ks ...string) {
	a.t.Helper()
	for _, k := range ks {
		if len(k) == 1 && k != "=" {
			k = "=" + k
		}
		a.run(a.send(kittest.Key(a.t, k)))
	}
}

// open goes to a section from anywhere and enters it.
func (a *app) open(sec int) {
	a.t.Helper()
	a.stacks[a.sec] = a.stacks[a.sec][:1]
	a.inMenu = true
	a.keys(string("1234567890"[sec]), "enter")
}

// choose puts the focus on a row.
func (a *app) choose(id string) {
	a.t.Helper()
	p := a.page()
	for _, r := range p.rows() {
		if r.id == id {
			p.focus = id
			a.inMenu = false
			return
		}
	}
	a.t.Fatalf("no row %q on\n%s", id, a.View())
}

// press is choose and Enter.
func (a *app) press1(id string) { a.t.Helper(); a.choose(id); a.keys("enter") }

// typed fills a field.
func (a *app) typed(id, text string) {
	a.t.Helper()
	a.choose(id)
	a.keys("ctrl+u", "="+text)
}

func (a *app) has(texts ...string) {
	a.t.Helper()
	v := flat(a.View())
	for _, s := range texts {
		if !strings.Contains(v, s) {
			a.t.Errorf("no %q on\n%s", s, a.View())
		}
	}
}

func (a *app) hasNot(texts ...string) {
	a.t.Helper()
	v := flat(a.View())
	for _, s := range texts {
		if strings.Contains(v, s) {
			a.t.Errorf("%q on\n%s", s, a.View())
		}
	}
}

var ansi = regexp.MustCompile("\x1b\\[[0-9;]*m")

// flat is the page of a screen as one line of words, without the menu.
func flat(v string) string {
	var out []string
	for _, l := range strings.Split(ansi.ReplaceAllString(v, ""), "\n") {
		if _, r, found := strings.Cut(l, "│"); found {
			l = r
		}
		out = append(out, strings.Fields(l)...)
	}
	return strings.Join(out, " ")
}

// sent checks the changing requests after the first n.
func (a *app) sent(want ...string) {
	a.t.Helper()
	var got []string
	for _, r := range a.api.Sent() {
		if r.Path != "/storage/plan" {
			got = append(got, r.String())
		}
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		a.t.Errorf("sent\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}

func width(s string) int { return kit.Width(s) }
