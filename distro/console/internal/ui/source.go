// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"context"
	"errors"
	"slices"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
)

// source is one GET answer, kept fresh while a page needs it.
type source struct {
	path  string
	every time.Duration
	make  func() any

	val     any // the last good answer
	err     error
	at      time.Time // of the last answer, good or not
	good    time.Time // of the last good one
	loading bool
	// seq counts the requests: only the answer to the last one counts.
	seq int
	// loud is the page where the person asked for fresh data.
	loud *page
}

func answer[T any]() any { return new(T) }

// sources are the answers more than one page shows.
var sources = map[string]source{
	"system":      {path: "/system", every: 10 * time.Second, make: answer[client.System]},
	"history":     {path: "/system/history", every: 10 * time.Second, make: answer[client.History]},
	"notices":     {path: "/notices", every: 30 * time.Second, make: answer[client.Notices]},
	"storage":     {path: "/storage", every: 15 * time.Second, make: answer[client.Storage]},
	"disks":       {path: "/disks", every: 30 * time.Second, make: answer[client.Disks]},
	"services":    {path: "/services", every: 15 * time.Second, make: answer[client.Services]},
	"update":      {path: "/system/update/status", every: 15 * time.Second, make: answer[client.Update]},
	"sharing":     {path: "/sharing", every: 30 * time.Second, make: answer[client.Sharing]},
	"network":     {path: "/network", every: 10 * time.Second, make: answer[client.Network]},
	"connections": {path: "/network/connections", every: 10 * time.Second, make: answer[client.Connections]},
	"firewall":    {path: "/firewall", every: 15 * time.Second, make: answer[client.Firewall]},
	"ssh":         {path: "/ssh", every: 15 * time.Second, make: answer[client.SSH]},
	"users":       {path: "/users", every: 30 * time.Second, make: answer[client.Users]},
}

// menuSources give the signs in the menu; every page keeps them.
var menuSources = []string{"storage", "disks", "services", "update", "notices", "network"}

func (m *Model) source(key string) *source {
	s := m.src[key]
	if s == nil {
		def, known := sources[key]
		if path := journalPath(key); path != "" {
			def, known = source{path: path, every: 3 * time.Second, make: answer[client.Journal]}, true
		}
		if !known {
			panic("no source " + key)
		}
		s = &def
		m.src[key] = s
	}
	return s
}

// data is the last good answer of a source, nil before the first.
func data[T any](m *Model, key string) *T {
	v, _ := m.source(key).val.(*T)
	return v
}

// lost is the error of a source that has nothing to show, "" otherwise.
func (m *Model) lost(keys ...string) string {
	for _, k := range keys {
		if s := m.source(k); s.val == nil && s.err != nil {
			return m.readErr(s.err)
		}
	}
	return ""
}

// aged tells since when the data of a page are old, nil while all of it is
// refreshed.
func (m *Model) aged(p *page) []row {
	var old *source
	for _, k := range slices.Concat(p.needs, p.also) {
		if s := m.src[k]; s != nil && s.failing() && (old == nil || s.good.Before(old.good)) {
			old = s
		}
	}
	if old == nil {
		return nil
	}
	at := old.good.Local().Format("15:04")
	if m.o.Now().Sub(old.good) >= 12*time.Hour {
		at = m.when(old.good)
	}
	return m.para(warn.sign() + " " + m.t("tui.stale", "time", at) + " " + m.readErr(old.err))
}

// failing: there is an answer to show, but the last request brought none. No
// server at all has a screen of its own.
func (s *source) failing() bool {
	return s.val != nil && s.err != nil && !errors.Is(s.err, client.ErrDown)
}

// waiting is the row of a page whose sources have not answered yet, nil when
// all have.
func (m *Model) waiting(keys ...string) []row {
	if e := m.lost(keys...); e != "" {
		return append(m.para(e), row{}, button("retry", m.t("common.retry"), "tui.k.run", func() tea.Cmd { return m.refresh(true) }))
	}
	for _, k := range keys {
		if m.source(k).val == nil {
			return []row{{text: m.t("common.loading"), dim: true}}
		}
	}
	return nil
}

// reload is F5: the person is told when the data could not be refreshed.
func (m *Model) reload() tea.Cmd {
	p := m.page()
	for _, k := range slices.Concat(p.needs, p.also) {
		m.source(k).loud = p
	}
	return m.refresh(true)
}

// overtake drops the answers still on their way: they may be from before a
// change that has just been made.
func (m *Model) overtake() {
	for _, s := range m.src {
		if s.loading {
			s.seq++
			s.loading, s.at = false, time.Time{}
		}
	}
}

// refresh asks for what the current page needs and is not fresh; now: also
// for what is.
func (m *Model) refresh(now bool) tea.Cmd {
	if m.login != nil || m.down {
		return nil
	}
	var cmds []tea.Cmd
	at := m.o.Now()
	ask := func(key string, force bool) {
		s := m.source(key)
		if s.loading {
			return
		}
		every := s.every
		if u, ok := s.val.(*client.Update); ok && u.Update.Operation != nil {
			every = 2 * time.Second
		}
		if n, ok := s.val.(*client.Network); ok && n.Change.Pending() {
			every = 2 * time.Second
		}
		if !force && !s.at.IsZero() && (m.o.Still || at.Sub(s.at) < every) {
			return
		}
		s.loading = true
		s.seq++
		seq := s.seq
		val := s.make()
		cmds = append(cmds, m.do(func(ctx context.Context) error { return m.c.Get(ctx, s.path, val) }, func(err error) tea.Cmd {
			if seq != s.seq {
				return nil
			}
			s.loading = false
			s.at = m.o.Now()
			s.err = err
			loud := s.loud
			s.loud = nil
			if err == nil {
				first := s.val == nil
				s.val, s.good = val, s.at
				if n, ok := val.(*client.Network); ok && first && n.Change.Pending() && m.login == nil && m.quit == nil {
					// Somebody has logged in to confirm the address: a minute is short.
					return m.goTo(secNetwork, m.changePage())
				}
				return nil
			}
			if code := client.Code(err); code == "unauthorized" || code == "csrf" || err == client.ErrDown {
				return m.fail(err)
			}
			if s.val != nil && loud != nil && loud == m.page() {
				m.say(m.readErr(err), true)
			}
			return nil // the pages of this source tell it
		}))
	}
	done := map[string]bool{}
	p := m.page()
	needs := p.needs
	if now {
		needs = slices.Concat(needs, p.also)
	}
	for _, k := range needs {
		if !done[k] {
			ask(k, now)
			done[k] = true
		}
	}
	for _, k := range menuSources {
		if !done[k] {
			ask(k, now && m.source(k).at.IsZero())
			done[k] = true
		}
	}
	return tea.Batch(cmds...)
}

// stale forgets how fresh sources are, so that the next refresh asks again.
func (m *Model) stale(keys ...string) {
	for _, k := range keys {
		m.source(k).at = time.Time{}
	}
}
