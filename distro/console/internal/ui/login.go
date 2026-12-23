// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"context"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/i18n"
)

type loginState struct {
	page *page
	// locked: the session goes on because an operation runs; the same person
	// returns to the same screen.
	locked bool
	user   string
	// err is a function: F2 changes its language too.
	err func() string
	// said is what the work of the last session ended with, for user only.
	said    string
	saidBad bool
}

// loginW is the width of the log-in block, loginX its place.
const (
	loginW = 46
	loginX = 18
)

// toLogin shows the log-in screen. why is a text key. Whatever was typed in
// forms is forgotten; the section stays.
func (m *Model) toLogin(why string, locked bool) {
	name := m.o.User
	if u := m.c.User(); u != "" && (locked || !m.o.Kiosk) {
		name = u // the server's own screen shows no names to strangers
	}
	st := &loginState{locked: locked, user: m.c.User()}
	if why != "" {
		st.err = func() string { return m.t(why) }
	}
	m.quit, m.help, m.msg = nil, false, ""
	if !locked {
		m.gen++
		m.busy = false
		m.src = map[string]*source{}
		m.forgetForms()
		m.stacks = [numSections][]*page{}
		m.inMenu = true
	}
	in := kit.NewInput(name, false)
	in.Width = 24
	in.CharLimit = 64
	pw := kit.NewInput("", true)
	pw.Width = 24
	f := &kit.Form{Fields: []*kit.Field{
		{ID: "user", Label: "tui.login.name", In: in},
		{ID: "password", Label: "login.password", In: pw},
	}}
	p := &page{form: f, title: func() string { return "" }}
	if name != "" {
		p.focus = "password"
	}
	p.rows = func() []row {
		title := m.t("tui.login.title")
		if st.locked {
			title = m.t("tui.login.locked_title")
		}
		rows := []row{{text: title, bold: true}, {}}
		w := f.LabelWidth(func(k string) string { return m.t(k) })
		for i, x := range f.Fields {
			r := row{id: x.ID, field: x, label: w, text: m.t(x.Label), verb: "tui.k.next"}
			if i == 1 {
				r.verb = "tui.k.login"
				r.act = func() tea.Cmd { return m.tryLogin(st, f) }
			}
			rows = append(rows, r)
		}
		rows = append(rows, row{})
		for _, l := range kit.Wrap(m.t("login.hint"), loginW-2) {
			rows = append(rows, row{text: l, dim: true})
		}
		rows = append(rows, row{}, row{})
		if m.info.Hostname != "" {
			rows = append(rows, row{text: m.t("tui.web_at", "url", "https://"+m.info.Hostname+".local")})
		}
		if !m.o.ASCII {
			rows = append(rows, row{text: m.t("common.language") + ": " + i18n.Names[m.d.Lang] + " (F2)"})
		}
		rows = append(rows, row{})
		if m.busy {
			rows = append(rows, row{text: m.t("tui.login.checking")})
		} else if st.err != nil {
			for _, l := range kit.Wrap(m.a(st.err()), loginW-2) {
				rows = append(rows, row{text: l, bold: true})
			}
		}
		return rows
	}
	st.page = p
	m.login = st
}

// forgetForms wipes what was typed: passwords do not outlive the session.
func (m *Model) forgetForms() {
	for sec := range m.stacks {
		m.forget(sec)
	}
}

func (m *Model) tryLogin(st *loginState, f *kit.Form) tea.Cmd {
	user, pw := f.Value("user"), f.Get("password").In.Value()
	if user == "" || pw == "" {
		st.err = func() string { return m.t("tui.login.empty") }
		return nil
	}
	f.Get("password").In.SetValue("")
	m.busy = true
	st.err = nil
	return m.do(func(ctx context.Context) error { return m.c.Login(ctx, user, pw) }, func(err error) tea.Cmd {
		m.busy = false
		if m.login != st {
			return nil
		}
		if err != nil {
			if err == client.ErrDown {
				return m.fail(err)
			}
			st.err = func() string { return m.readErr(err) }
			return nil
		}
		if st.locked && m.c.User() != st.user {
			// Somebody else: the forms are not theirs.
			m.forgetForms()
			m.stacks = [numSections][]*page{}
			m.src = map[string]*source{}
			m.inMenu = true
		}
		m.gen++
		for _, s := range m.src {
			s.loading = false
		}
		m.login, m.quit = nil, nil
		if st.said != "" && m.c.User() == st.user {
			m.say(st.said, st.saidBad)
		}
		m.lastKey = m.o.Now()
		return m.refresh(false)
	})
}
