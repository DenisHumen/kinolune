// SPDX-License-Identifier: MPL-2.0

package ui

import tea "github.com/charmbracelet/bubbletea"

func (m *Model) powerPage() *page {
	p := &page{title: func() string { return m.t("task.power") }}
	act := func(name, ask string) row {
		key := "power." + name
		return button(name, more(m.t(key)), "tui.k.run", func() tea.Cmd {
			return m.guarded(question{path: "/power/" + name, title: func() string { return m.t(ask) }, texts: func() []string {
				if m.Working() { // a pool is being created
					return []string{m.t(key + "_text"), m.t("tui.quit_busy")}
				}
				return []string{m.t(key + "_text")}
			},
				ok:    func() string { return m.t(key) },
				after: func() tea.Cmd { m.say(m.t(key+"_going"), false); return nil }})
		})
	}
	p.rows = func() []row {
		return []row{act("reboot", "node.reboot_q"), act("poweroff", "node.poweroff_q"), {},
			button("logout", m.t("tui.logout"), "tui.k.run", func() tea.Cmd { return m.leave("") })}
	}
	return p
}
