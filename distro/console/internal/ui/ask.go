// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"maps"
	"regexp"
	"slices"
	"strings"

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
			key := "power.inhibit_watching"
			if why == "recording" {
				key = "power.inhibit_recording"
			}
			out = append(out, m.para(warn.sign()+" "+m.t(key))...)
			continue
		}
		// A disk of a pool is being filled, or its copies are compared (BUG-397).
		if pool, state, ok := strings.Cut(why, ": "); ok && who == "kinolune-storage" && (state == "rebuilding" || state == "checking" || state == "changing") {
			out = append(out, m.para(warn.sign()+" "+m.t("power.inhibit_"+state, "pool", pool))...)
			continue
		}
		out = append(out, row{text: "  " + m.cut(warn.sign()+" "+who+": "+why, bodyW-2)})
	}
	if len(out) > 0 {
		out = append(m.para(m.t("tui.inhibitors")), out...)
	}
	return out
}

// question is a request the server does only after a second step.
type question struct {
	method string // "": POST
	path   string
	body   map[string]any
	title  func() string
	texts  func() []string
	ok     func() string
	after  func() tea.Cmd
	// refused is an own answer to an error of the first step (nil: none); it
	// returns false for the errors it leaves to the common handling.
	refused func(err error) (tea.Cmd, bool)
}

// guarded asks before such a request. The server answers the first one with a
// one-time token and the work it would break; the person sees that work
// before agreeing. A token lives a minute: when it is over, the page asks
// again with the work of that moment.
func (m *Model) guarded(q question) tea.Cmd {
	if q.method == "" {
		q.method = "POST"
	}
	from := m.page()
	return m.token(q, func(now *client.Error) tea.Cmd {
		if m.inMenu || m.page() != from {
			return nil // the person went elsewhere: no question there
		}
		var p *page
		p = m.confirmPage(q.title, q.texts, q.ok, func() tea.Cmd {
			with := map[string]any{"confirm": now.Confirm}
			maps.Copy(with, q.body)
			return m.changeOr(q.method, q.path, with, nil, func() tea.Cmd { m.close(p); return q.after() }, func(err error) (tea.Cmd, bool) {
				if client.Code(err) != "confirmation_invalid" {
					return nil, false
				}
				return m.token(q, func(next *client.Error) tea.Cmd {
					now = next
					p.focus, p.free, p.born = "cancel", "", m.o.Now()
					if m.page() == p {
						m.say(m.errText(err), true)
					}
					return nil
				}), true
			})
		})
		ask := p.rows
		p.rows = func() []row {
			rows := ask()
			busy := m.inhibitors(now.Inhibitors)
			// A new address has its own words: it may break more than what is
			// listed (copies to shares), and not all of that.
			if len(busy) == 0 || q.method != "POST" {
				return rows
			}
			return slices.Insert(rows, len(rows)-2, append(busy, row{})...)
		}
		return m.push(p)
	})
}

// token sends a request the server will not do yet and gives next its answer.
func (m *Model) token(q question, next func(*client.Error) tea.Cmd) tea.Cmd {
	body := q.body
	if body == nil {
		body = map[string]any{}
	}
	return m.changeOr(q.method, q.path, body, nil, nil, func(err error) (tea.Cmd, bool) {
		e, is := err.(*client.Error)
		if !is || e.Code != "confirmation_required" {
			if q.refused != nil {
				return q.refused(err)
			}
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
