// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// Line is a row of a page for a program without a full screen.
type Line struct {
	ID   string // of a row that can be chosen
	Text string
	// Input: the row takes text; Secret: it must not be echoed.
	Input, Secret bool
}

// Text is a text of the program's language.
func (m *Model) Text(key string, kv ...any) string { return m.t(key, kv...) }

// Header is the version, the name and the address of the server.
func (m *Model) Header() string {
	parts := []string{strings.TrimSpace("Kinolune OS " + client.Release(m.info.OSVersion))}
	for _, s := range []string{m.info.Hostname, m.o.Addr()} {
		if s != "" {
			parts = append(parts, s)
		}
	}
	return strings.Join(parts, ", ")
}

// Down tells that the management service does not answer.
func (m *Model) Down() bool { return m.down }

// LoggedIn tells whether somebody is.
func (m *Model) LoggedIn() bool { return m.login == nil }

// InMenu tells that no section is open.
func (m *Model) InMenu() bool { return m.login == nil && m.inMenu }

// Message is what the last action said, once.
func (m *Model) Message() string {
	s := m.msg
	if m.login != nil && m.login.err != nil {
		s, m.login.err = m.login.err(), nil
	}
	m.msg = ""
	return s
}

// Sections are the names of the sections with their signs.
func (m *Model) Sections() []string {
	out := make([]string, numSections)
	for i, k := range sectionNames {
		out[i] = m.t(k)
		if lv := m.sectionLevel(i); lv == warn || lv == bad {
			out[i] += " " + lv.sign()
		}
	}
	return out
}

// Section opens a section from its first page.
func (m *Model) Section(i int) tea.Cmd {
	cmd := m.goTo(i, nil)
	m.inMenu = false
	return cmd
}

// Page is the title and the rows of the current page. A log is only read: its
// keys are choices instead of its lines.
func (m *Model) Page() (string, []Line) {
	p := m.page()
	var out []Line
	for _, r := range m.rowsOf(p) {
		if r.cont {
			continue // the terminal wraps a paragraph itself
		}
		l := Line{ID: r.id, Text: r.text}
		if r.full != "" {
			l.Text = r.full
		}
		if f := r.field; f != nil {
			row := f.Row(false, r.text, 0)
			if f.Kind == kit.Text {
				l.Input, l.Secret = true, f.In.EchoMode != 0
				row = r.text
				if v := f.In.Value(); v != "" && !l.Secret {
					row += ": " + v
				}
			}
			l.Text = strings.TrimSpace(row)
		}
		if p.wide {
			l.ID = ""
		}
		out = append(out, l)
	}
	if p.wide {
		out = append(out, Line{}, Line{ID: "e", Text: m.t("tui.errors_only")}, Line{ID: "/", Text: m.t("tui.search")})
	}
	return p.title(), out
}

// Shown is s with the characters this terminal has: signs are always words
// here, letters only go away without UTF-8.
func (m *Model) Shown(s string) string {
	if m.o.ASCII {
		return kit.ASCII(s)
	}
	return kit.Signs(s)
}

// Idle tells that nobody has touched the keys of an open session for too long.
func (m *Model) Idle() bool { return m.login == nil && m.IdleIn() <= 0 }

// IdleIn is the time until then.
func (m *Model) IdleIn() time.Duration { return idleLimit - m.o.Now().Sub(m.lastKey) }

// Touch tells that the person is here.
func (m *Model) Touch() { m.lastKey = m.o.Now() }

// Expire ends an idle session.
func (m *Model) Expire() tea.Cmd { return m.leave("login.expired") }

// Refresh asks for everything the page shows again.
func (m *Model) Refresh() tea.Cmd { return m.refresh(true) }

// Choose does what Enter does on a row; a list of values goes to the next one.
func (m *Model) Choose(id string) tea.Cmd {
	p := m.page()
	if p.wide {
		cmd, _ := p.key(id)
		return cmd
	}
	for _, r := range p.rows() {
		if r.id != id {
			continue
		}
		p.focus = id
		if r.field != nil && r.field.Kind != kit.Text {
			return r.field.Update(tea.KeyMsg{Type: tea.KeySpace, Runes: []rune{' '}})
		}
		return m.press(p, r)
	}
	return nil
}

// Fill puts text into a field.
func (m *Model) Fill(id, text string) {
	for _, r := range m.page().rows() {
		if r.id == id && r.field != nil {
			r.field.In.SetValue(text)
		}
	}
}

// Back is Esc.
func (m *Model) Back() tea.Cmd { return m.goBack(m.page()) }

// Close ends the session on the server, whatever the screen shows.
func (m *Model) Close() { m.c.Logout(m.o.Ctx) }
