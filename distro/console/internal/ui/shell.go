// SPDX-License-Identifier: MPL-2.0

package ui

import tea "github.com/charmbracelet/bubbletea"

// shellPage is the way to the ordinary terminal. The program runs no command
// itself: it only ends. Over SSH the shell that started it is there again; on
// the server's own screen systemd starts the log-in of the system.
func (m *Model) shellPage() *page {
	p := &page{title: func() string { return m.t("tui.shell") }}
	p.rows = func() []row {
		text := "tui.shell_ssh"
		if m.o.Kiosk {
			text = "tui.shell_screen"
		}
		rows := append(m.para(m.t(text)), row{})
		rows = append(rows, m.para(m.t("tui.shell_back"))...)
		if m.o.Kiosk {
			rows = append(rows, m.para(m.t("tui.shell_exit"))...)
		}
		rows = append(rows, row{})
		if m.Working() {
			rows = append(append(rows, m.para(m.t("tui.quit_busy"))...), row{})
		}
		return append(rows, button("shell", m.t("tui.shell_go"), "tui.k.run", func() tea.Cmd { return m.end(ExitShell) }))
	}
	return p
}

// toShell is F3. Before the log-in there is nothing to lose, so it goes there
// at once; in a session it opens the page that tells the way back.
func (m *Model) toShell() tea.Cmd {
	switch {
	case m.login != nil && m.login.locked, m.quit != nil, m.busy:
		return nil // somebody's work is still running
	case m.login != nil, m.down:
		return m.end(ExitShell)
	case m.small():
		return nil
	}
	m.help = false
	cmd := m.goTo(secShell, nil)
	m.inMenu = false
	return cmd
}
