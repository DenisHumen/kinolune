// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"strings"

	"github.com/charmbracelet/lipgloss"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// size is the size of the screen drawn: a terminal that does not tell its
// size counts as 80x24.
func (m *Model) size() (int, int) { return m.w, m.h }

// small tells that the screen has no room for the pages.
func (m *Model) small() bool { return m.w < minW || m.h < minH }

// bodyH is the height of the list of a page.
func (m *Model) bodyH() int {
	// header, blank, title, blank … message, rule, keys
	return max(1, m.h-7)
}

// View implements tea.Model.
func (m *Model) View() string {
	w, h := m.size()
	m.hits = m.hits[:0]
	if m.small() {
		out := kit.Wrap(m.a(m.t("tui.small", "w", w, "h", h)), max(w, 10))
		return strings.Join(out[:min(len(out), max(h, 1))], "\n")
	}
	left := (w - minW) / 2
	var lines []string
	switch {
	case m.help:
		lines = m.frame(m.helpLines(), m.keyLine("tui.k.anykey"))
	case m.down && m.quit == nil:
		lines = m.downLines()
	case m.login != nil:
		lines = m.loginLines()
	default:
		lines = m.pageLines(left)
	}
	pad := strings.Repeat(" ", left)
	for i := range lines {
		if lines[i] != "" && left > 0 {
			lines[i] = pad + lines[i]
		}
	}
	out := strings.Join(lines, "\n")
	if m.o.ASCII {
		out = kit.ASCII(out) // also what was typed into a field
	}
	if m.o.Console {
		out = kit.Console(out)
	}
	return out
}

// frame puts the header above and the keys below h-3 lines of content.
func (m *Model) frame(content []string, keys string) []string {
	_, h := m.size()
	out := make([]string, 0, h)
	name := m.a("Kinolune OS " + client.Release(m.info.OSVersion) + "  " + m.info.Hostname)
	if addr := m.o.Addr(); addr != "" {
		name += m.a(" · ") + addr
	}
	who := ""
	if m.login == nil || m.login.locked {
		who = m.c.User()
	}
	out = append(out, kit.Title.Render(kit.Truncate(kit.Fit(name, who, minW), minW)))
	for i := range h - 3 {
		l := ""
		if i < len(content) {
			l = content[i]
		}
		out = append(out, l)
	}
	return append(out, m.a(strings.Repeat("─", minW)), kit.Truncate(keys, minW))
}

func (m *Model) keyLine(keys ...string) string {
	var parts []string
	for _, k := range keys {
		if k != "" {
			parts = append(parts, m.t(k))
		}
	}
	return m.a(strings.Join(parts, " · "))
}

// draw is one row, w cells wide: the focused one is marked and inverted.
func (m *Model) draw(r row, focused bool, w int) string {
	if r.id == "" {
		s := kit.Truncate(m.a(r.text), w)
		switch {
		case r.bold:
			return kit.Title.Render(s)
		case r.dim:
			return kit.Dim.Render(s)
		}
		return paint(s)
	}
	if f := r.field; f != nil {
		s := f.Row(focused, m.a(r.text), r.label)
		if focused && f.Kind == kit.Text {
			// The input keeps its cursor: only the label is inverted.
			head := kit.Marker(true) + kit.Pad(m.a(r.text), r.label)
			return kit.Focus.Render(head) + strings.TrimPrefix(s, head)
		}
		s = kit.Truncate(s, w)
		if focused {
			return kit.Focus.Render(kit.Pad(s, w))
		}
		return s
	}
	s := kit.Truncate(kit.Marker(focused)+m.a(r.text), w)
	if focused {
		return kit.Focus.Render(kit.Pad(s, w))
	}
	return paint(s)
}

// paint colours the status sign that starts a row; its word stands beside it.
func paint(s string) string {
	t := strings.TrimLeft(s, " ")
	pad := s[:len(s)-len(t)]
	for _, x := range []struct {
		sign  string
		style lipgloss.Style
	}{{"●", kit.SignOK}, {"▲", kit.SignWarn}, {"■", kit.SignBad}, {"[ok]", kit.SignOK}, {"[!!]", kit.SignWarn}, {"[XX]", kit.SignBad}} {
		if rest, ok := strings.CutPrefix(t, x.sign); ok {
			return pad + x.style.Render(x.sign) + rest
		}
	}
	return s
}

// list draws the visible part of the rows of p in h lines. The focus is in
// it unless the person scrolled away from it. up and down tell what is hidden.
func (m *Model) list(p *page, w, h int, active bool) (lines []string, up, down bool, ids []string) {
	rows, at := m.chosen(p)
	out := func() bool { return at >= 0 && (at < p.top || at >= p.top+h) }
	if at >= 0 && (p.free != p.focus || out() && !p.scrolled && !p.hidden) {
		p.free = ""
		first, last := true, true
		for i, r := range rows {
			if r.id != "" && i < at {
				first = false
			}
			if r.id != "" && i > at {
				last = false
			}
		}
		switch {
		case first && at < h:
			p.top = 0 // the text above the first choice belongs to it
		case last && len(rows)-at <= h:
			p.top = len(rows) - h
		case at < p.top:
			p.top = at
		case at >= p.top+h:
			p.top = at - h + 1
		}
	}
	p.top = max(0, min(p.top, len(rows)-h))
	p.scrolled, p.hidden = false, out()
	for i := p.top; i < len(rows) && i < p.top+h; i++ {
		lines = append(lines, m.draw(rows[i], active && i == at, w))
		ids = append(ids, rows[i].id)
	}
	return lines, p.top > 0, p.top+h < len(rows), ids
}

// pageLines is the menu, the line and the page beside it.
func (m *Model) pageLines(left int) []string {
	_, h := m.size()
	p := m.page()
	active := !m.inMenu || m.quit != nil
	w, x := bodyW, menuW+2
	if p.wide {
		w, x = minW, 0
	}
	n := h - 3
	body := make([]string, n)
	right := ""
	if p.right != nil {
		right = m.a(p.right())
	}
	rowsH := m.bodyH()
	lines, up, down, ids := m.list(p, w, rowsH, active)
	if right == "" {
		switch {
		case up && down:
			right = "↑↓"
		case up:
			right = "↑"
		case down:
			right = "↓"
		}
		if m.o.ASCII && right != "" {
			right = "..."
		}
	}
	title := m.a(p.title())
	if right != "" {
		title = kit.Truncate(title, w-lipgloss.Width(right)-1)
	}
	body[1] = kit.Title.Render(kit.Fit(title, right, w))
	for i, l := range lines {
		body[3+i] = l
		if ids[i] != "" {
			m.hits = append(m.hits, hit{y: 4 + i, x0: left + x, x1: left + x + w, section: -1, id: ids[i]})
		}
	}
	if msg := m.message(); msg != "" {
		// A long message takes the last lines of the page.
		text := kit.Wrap(msg, w)
		for i, l := range text {
			if y := n - len(text) + i; y > 2 {
				body[y] = kit.Title.Render(kit.Pad(l, w))
			}
		}
	}
	if !p.wide {
		for i := range body {
			body[i] = m.menuCell(i-1, left) + m.a("│ ") + body[i]
		}
		body[0] = ""
	}
	return m.frame(body, m.keysOf(p))
}

// message is the line above the keys.
func (m *Model) message() string {
	if m.msg != "" {
		return m.a(m.msg)
	}
	if m.busy {
		return m.a(m.t("task.running") + "…")
	}
	return ""
}

func (m *Model) menuCell(i, left int) string {
	if i < 0 || i >= numSections {
		return strings.Repeat(" ", menuW)
	}
	m.hits = append(m.hits, hit{y: i + 2, x0: left, x1: left + menuW, section: i})
	sign := ""
	if lv := m.sectionLevel(i); lv == warn || lv == bad {
		sign = m.a(lv.sign())
	}
	name := kit.Pad(kit.Truncate(m.a(m.t(sectionNames[i])), 16), 16)
	here := m.inMenu && m.quit == nil && i == m.sec
	if here {
		return kit.Focus.Render(kit.Marker(true) + name + kit.Pad(sign, 6))
	}
	if i == m.sec {
		name = kit.Title.Render(name)
	}
	return kit.Marker(false) + name + paint(kit.Pad(sign, 6))
}

// keysOf is the last line: what the keys do here.
func (m *Model) keysOf(p *page) string {
	if m.inMenu && m.quit == nil {
		return m.keyLine("tui.k.move", "tui.k.open", "tui.k.sections", "tui.k.lang", "tui.k.help")
	}
	rows, at := m.chosen(p)
	if at < 0 {
		return m.keyLine("tui.k.scroll", p.hint, "tui.k.back", "tui.k.help")
	}
	r := rows[at]
	if p.form != nil {
		space := ""
		if r.toggle != nil || r.field != nil && r.field.Kind != kit.Text {
			space = "tui.k.mark"
			if r.field != nil && r.field.Kind == kit.Choice {
				space = "tui.k.change"
			}
		}
		verb := r.verb
		if r.field != nil {
			verb = "tui.k.next"
		}
		return m.keyLine("tui.k.field", space, verb, "tui.k.back")
	}
	if r.toggle != nil {
		return m.keyLine("tui.k.move", "tui.k.toggle", "tui.k.back", "tui.k.help")
	}
	if p.wide {
		return m.keyLine(r.verb, p.hint, "tui.k.back", "tui.k.help") // no room for the arrows
	}
	return m.keyLine("tui.k.move", r.verb, p.hint, "tui.k.back", "tui.k.help")
}

// loginLines is the log-in: one column in the middle. The question about
// leaving a locked screen stands in its place, without the menu: nobody has
// logged in.
func (m *Model) loginLines() []string {
	p := m.page()
	rows, at := m.chosen(p)
	body := make([]string, 4, m.h)
	keys := m.keyLine("tui.k.field", "tui.k.login", m.langKey(), m.shellKey())
	if m.quit != nil {
		rows = append([]row{{text: p.title(), bold: true}, {}}, rows...)
		at += 2
		keys = m.keyLine("tui.k.move", "tui.k.run", "tui.k.back")
	}
	for i, r := range rows {
		pad := loginX
		if r.id == "" {
			pad += 2
		} else {
			m.hits = append(m.hits, hit{y: len(body) + 1, x0: 0, x1: m.w, section: -1, id: r.id})
		}
		body = append(body, strings.Repeat(" ", pad)+m.draw(r, i == at, minW-pad))
	}
	return m.frame(body, keys)
}

func (m *Model) langKey() string {
	if m.o.ASCII {
		return ""
	}
	return "tui.k.lang"
}

// shellKey is where the ordinary log-in of the machine is.
func (m *Model) shellKey() string {
	if m.login != nil && m.login.locked && m.o.Kiosk {
		return ""
	}
	if m.o.Kiosk {
		return "tui.k.shell"
	}
	return "tui.k.quit"
}

func (m *Model) downLines() []string {
	body := make([]string, 4, m.h)
	add := func(s string) { body = append(body, strings.Repeat(" ", loginX+2)+s) }
	add(kit.Title.Render(m.a(m.t("tui.down"))))
	add("")
	for _, l := range kit.Wrap(m.a(m.t("tui.down_text")), loginW) {
		add(l)
	}
	add("")
	body = append(body, strings.Repeat(" ", loginX)+m.draw(row{id: "retry", text: m.t("common.retry")}, true, loginW))
	add("")
	if !m.tried.IsZero() {
		add(m.t("tui.down_tried", "time", m.tried.Local().Format("15:04:05")))
	}
	return m.frame(body, m.keyLine("tui.k.retry", m.langKey(), m.shellKey()))
}

// helpLines are the keys, in the place of the content.
func (m *Model) helpLines() []string {
	keys := []string{"move", "enter", "back", "tab", "space", "sections", "help", "lang", "shell", "refresh", "journal", "quit"}
	if m.o.TextSize != nil {
		keys = append(keys, "size")
	}
	if !m.o.Kiosk {
		keys = append(keys, "mouse")
	}
	out := []string{"", kit.Title.Render(m.a(m.t("tui.h.title"))), ""}
	for _, k := range keys {
		key, what, _ := strings.Cut(m.t("tui.h."+k), " | ")
		out = append(out, kit.Fit("  "+kit.Pad(m.a(key), 26)+m.a(what), "", minW))
	}
	return out
}
