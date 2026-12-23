// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"maps"
	"regexp"
	"slices"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
)

// ask is a confirmation of one request; done is said afterwards.
func (m *Model) ask(title func() string, body func() []string, ok func() string, method, path string, req any, done func() string) *page {
	var p *page
	p = m.confirmPage(title, body, ok, func() tea.Cmd {
		return m.change(method, path, req, nil, func() tea.Cmd {
			m.close(p)
			m.say(done(), false)
			return nil
		})
	})
	return p
}

// ours are the inhibitors a person can do something about: the system's own
// delaying ones say nothing to them. The same rule as in the web interface.
var ours = regexp.MustCompile(`(?i)alpha|kinolune|media`)

func (m *Model) inhibitors(list []client.Inhibitor) []row {
	var out []row
	for _, i := range list {
		if i.Mode != "block" && !ours.MatchString(i.Who+" "+i.Why) {
			continue
		}
		who, why := i.Who, i.Why
		if who == "alpha-media" {
			who, why = m.t("svc.name.alpha-media.service"), m.t("power.inhibit_playback")
		}
		out = append(out, row{text: "  " + m.cut(warn.sign()+" "+who+": "+why, bodyW-2)})
	}
	if len(out) > 0 {
		out = append(m.para(m.t("tui.inhibitors")), out...)
	}
	return out
}

// guarded is a request that ends with a reboot. The server answers the first
// one with a one-time token and the work it would break; the person sees that
// work before agreeing.
func (m *Model) guarded(path string, body map[string]any, title func() string, texts func() []string, ok func() string, after func() tea.Cmd) tea.Cmd {
	return m.token(path, body, func(first *client.Error) tea.Cmd {
		token := first.Confirm
		var p *page
		send := func(again func(error) (tea.Cmd, bool)) tea.Cmd {
			with := map[string]any{"confirm": token}
			maps.Copy(with, body)
			return m.changeOr("POST", path, with, nil, func() tea.Cmd { m.close(p); return after() }, again)
		}
		p = m.confirmPage(title, texts, ok, func() tea.Cmd {
			return send(func(err error) (tea.Cmd, bool) {
				if client.Code(err) != "confirmation_invalid" {
					return nil, false
				}
				// The page stood open longer than the token lives. The person
				// has just agreed: a new token, once.
				return m.token(path, body, func(next *client.Error) tea.Cmd {
					token = next.Confirm
					return send(nil)
				}), true
			})
		})
		ask := p.rows
		p.rows = func() []row {
			rows := ask()
			busy := m.inhibitors(first.Inhibitors)
			if len(busy) == 0 {
				return rows
			}
			return slices.Insert(rows, len(rows)-2, append(busy, row{})...)
		}
		return m.push(p)
	})
}

// token sends a request the server will not do yet and gives next its answer.
func (m *Model) token(path string, body map[string]any, next func(*client.Error) tea.Cmd) tea.Cmd {
	return m.changeOr("POST", path, body, nil, nil, func(err error) (tea.Cmd, bool) {
		e, is := err.(*client.Error)
		if !is || e.Code != "confirmation_required" {
			return nil, false
		}
		return next(e), true
	})
}

// checkbox is «[x] text».
func checkbox(on bool, s string) string {
	if on {
		return "[x] " + s
	}
	return "[ ] " + s
}
