// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"regexp"
	"slices"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

var windowRE = regexp.MustCompile(`^\d{2}:\d{2}-\d{2}:\d{2}$`)

func (m *Model) updateState(s string) (level, string) {
	switch s {
	case "up-to-date":
		return ok, m.t("upd.state.up-to-date")
	case "available", "downloaded", "staged", "rollback-queued":
		return warn, m.t("upd.state." + s)
	}
	return unknown, m.t("upd.state.unknown")
}

func (m *Model) channelName(c string) string {
	if key := "upd.channel." + c; m.d.Has(key) {
		return m.t(key)
	}
	return c
}

func (m *Model) updatesPage() *page {
	p := &page{title: func() string { return m.t("tab.updates") }, needs: []string{"update"}}
	p.rows = func() []row {
		if w := m.waiting("update"); w != nil {
			return w
		}
		s := data[client.Update](m, "update")
		u := s.Update
		var rows []row
		if u.Operation != nil {
			name := u.Operation.Kind
			if key := "upd.op." + name; m.d.Has(key) {
				name = m.t(key)
			}
			took := ""
			if !u.Operation.StartedAt.IsZero() {
				took = m.elapsed(u.Operation.StartedAt)
			}
			rows = append(rows, row{text: kit.Fit(m.spin()+" "+name, took, bodyW), bold: true})
		} else {
			lv, word := m.updateState(u.State)
			rows = append(rows, m.state(lv, word))
			if u.PendingApply {
				rows = append(rows, row{text: "  " + m.t("upd.pending"), dim: true})
			}
		}
		if s.RollbackQueued {
			rows = append(rows, m.indented(m.t("upd.rollback_queued"))...)
		}
		if u.LastError != nil && u.Operation == nil {
			if key := "upd.err." + u.LastError.Code; m.d.Has(key) {
				rows = append(rows, m.indented(m.t(key, "v", client.ShowVersion(u.LastError.Version)))...)
			} else {
				rows = append(rows, m.indented(m.t("tui.upd_failed"))...)
				rows = append(rows, m.indented(m.cut(u.LastError.Message, 3*(bodyW-2)))...)
			}
		}
		rows = append(rows, row{})
		current := client.ShowVersion(u.CurrentVersion)
		if current == "" {
			current = s.Booted.Name()
		}
		// A version with its build leaves no room beside it: the result gets a line
		// of its own, the size is on the button.
		available, staged, last, result, checked, window := u.Available.Name(), "", "", "", "", ""
		if s.Staged.Name() != u.Available.Name() {
			staged = s.Staged.Name()
		}
		if u.LastCheck != nil {
			checked = m.when(*u.LastCheck)
		}
		if s.NextWindow != nil {
			window = m.when(*s.NextWindow)
		}
		if a := s.LastApply; a != nil {
			last = client.ShowVersion(a.Version)
			if key := "upd.result." + a.Result; m.d.Has(key) {
				result = m.t(key)
			}
		}
		rows = append(rows, m.facts(m.t("upd.current"), current, m.t("upd.available"), available, m.t("upd.staged"), staged,
			m.t("upd.previous"), s.Rollback.Name(), m.t("upd.last_check"), checked, m.t("upd.next_window"), window,
			m.t("upd.last_apply"), last, "", result)...)
		if u.Failed && u.Available != nil {
			rows = append(rows, row{})
			rows = append(rows, m.indented(m.t("upd.failed", "v", u.Available.Name()))...)
		}
		if u.Older != nil {
			rows = append(rows, row{})
			rows = append(rows, m.indented(m.t("upd.older", "v", u.Older.Name()))...)
		}
		if u.Available != nil && u.Rollout != nil {
			notes := u.Rollout.Notes[m.d.Lang]
			if notes == "" {
				notes = u.Rollout.Notes["en"]
			}
			if notes != "" {
				rows = append(rows, row{}, row{text: m.t("upd.whats_new", "v", u.Available.Name()), bold: true})
				rows = append(rows, m.indented(notes)...)
			}
		}
		rows = append(rows, row{})
		if u.Operation == nil {
			rows = append(rows, m.updateActions(s)...)
		}
		set := m.t("tui.channel", "c", strings.ToLower(m.channelName(s.Settings.Channel)))
		if s.Settings.Window != "" {
			set += ", " + s.Settings.Window
		}
		return append(rows, button("settings", m.cut(m.t("upd.settings")+": "+set, bodyW-2), "tui.k.open",
			func() tea.Cmd { return m.push(m.updateSettings()) }))
	}
	return p
}

// updateActions are the steps the agent takes in this state; none while it
// works.
func (m *Model) updateActions(s *client.Update) []row {
	u := s.Update
	v := u.Available.Name()
	if v == "" {
		v = s.Staged.Name()
	}
	const path = "/system/update/"
	send := func(id, label, method, to string, body any, said string) row {
		return button(id, label, "tui.k.run", func() tea.Cmd {
			return m.change(method, path+to, body, nil, func() tea.Cmd { m.say(m.t(said), false); return nil })
		})
	}
	var rows []row
	if u.State == "available" {
		label := m.t("upd.download")
		if u.Rollout != nil && u.Rollout.Size > 0 {
			label += " (" + m.bytes(u.Rollout.Size) + ")"
		}
		rows = append(rows, send("download", label, "POST", "download", nil, "upd.downloading"))
	}
	ready := u.State == "available" || u.State == "downloaded" || u.State == "staged"
	if ready {
		rows = append(rows, button("apply", more(m.t("upd.apply_now")), "tui.k.run", func() tea.Cmd {
			return m.guarded(question{path: path + "apply", body: map[string]any{"when": "now"},
				title: func() string { return m.t("node.apply_q", "v", v) },
				texts: func() []string {
					return []string{m.t("upd.apply_now_text"), m.t("tui.apply_safe", "v", client.ShowVersion(u.CurrentVersion))}
				},
				ok:    func() string { return m.t("upd.apply_now_ok") },
				after: func() tea.Cmd { m.say(m.t("upd.applying"), false); return nil }})
		}))
	}
	if u.PendingApply {
		rows = append(rows, send("unwindow", m.t("upd.cancel_window"), "DELETE", "apply", nil, "common.saved"))
	} else if ready {
		label := m.t("upd.apply_window")
		if from, to, found := strings.Cut(s.Settings.Window, "-"); found {
			label = m.t("tui.apply_at", "from", from, "to", to)
		}
		rows = append(rows, send("window", label, "POST", "apply", map[string]any{"when": "maintenance"}, "upd.scheduled"))
	}
	if s.Rollback != nil && !s.RollbackQueued {
		old := s.Rollback.Name()
		rows = append(rows, button("rollback", more(m.t("tui.rollback_to", "v", old)), "tui.k.run", func() tea.Cmd {
			return m.guarded(question{path: path + "rollback", body: map[string]any{"reboot": true},
				title: func() string { return m.t("node.rollback_q", "v", old) },
				texts: func() []string { return []string{m.t("tui.rollback_text")} },
				ok:    func() string { return m.t("upd.rollback_ok") },
				after: func() tea.Cmd { m.say(m.t("upd.rolling_back"), false); return nil }})
		}))
	}
	return append(rows, send("check", m.t("upd.check"), "POST", "check", nil, "upd.checking"))
}

func (m *Model) updateSettings() *page {
	now := data[client.Update](m, "update").Settings
	choice := func(id, label, value string, values ...string) (*kit.Field, func() string) {
		// A value this program does not know stays as it is.
		if value != "" && !slices.Contains(values, value) {
			values = append(values, value)
		}
		f := &kit.Field{ID: id, Label: label, Kind: kit.Choice, Opts: make([]string, len(values))}
		for i, v := range values {
			if v == value {
				f.Sel = i
			}
		}
		return f, func() string {
			for i, v := range values {
				f.Opts[i] = v
				if key := "upd." + id + "." + v; m.d.Has(key) {
					f.Opts[i] = m.t(key)
				}
			}
			return values[f.Sel]
		}
	}
	fc, channel := choice("channel", "upd.channel", now.Channel, "stable", "beta")
	fa, auto := choice("auto", "tui.upd_auto", now.Auto, "off", "download", "install")
	fw := textField("window", "upd.window", false)
	fw.In.Width = 12
	fw.In.SetValue(now.Window)
	f := &kit.Form{Fields: []*kit.Field{fc, fa, fw}}
	p := &page{title: func() string { return m.t("tab.updates") + " / " + m.t("upd.settings") }, form: f, needs: []string{"update"}}
	save := func() tea.Cmd {
		body := map[string]string{}
		if c := channel(); c != now.Channel {
			body["channel"] = c
		}
		if a := auto(); a != now.Auto {
			body["auto"] = a
		}
		if w := f.Value("window"); w != now.Window {
			if w != "" && !windowRE.MatchString(w) {
				return m.refuse(p, "window", m.t("node.window_bad"))
			}
			body["window"] = w
		}
		if len(body) == 0 {
			m.pop()
			return nil
		}
		put := func() tea.Cmd {
			return m.changeOr("PUT", "/system/update/settings", body, nil, func() tea.Cmd {
				m.close(p)
				return m.saved()
			}, func(err error) (tea.Cmd, bool) {
				if _, w := body["window"]; w && client.Code(err) == "bad_request" {
					if m.page() != p {
						m.pop()
					}
					return m.refuse(p, "window", m.t("node.window_bad")), true
				}
				return nil, false
			})
		}
		if c, changed := body["channel"]; changed {
			return m.push(m.confirmPage(func() string { return m.t("node.channel_q") }, func() []string { return []string{m.t("upd.channel_text")} },
				func() string { return m.t("node.channel_ok", "c", m.channelName(c)) }, put))
		}
		return put()
	}
	p.rows = func() []row {
		channel()
		auto()
		rows := append(m.formRows(f), row{})
		rows = append(rows, m.para(m.t("upd.settings_hint"))...)
		return append(rows, row{}, button("save", m.t("common.save"), "tui.k.run", save))
	}
	return p
}
