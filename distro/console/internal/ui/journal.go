// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"fmt"
	"net/url"
	"strconv"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// How much of a log is asked for: a filter looks further back.
const (
	journalLines  = 200
	journalFilter = 1000 // the most the server gives
)

// journalKey names the source of a unit's log.
func journalKey(unit string, lines int) string {
	return "journal " + strconv.Itoa(lines) + " " + unit
}

// journalPath is the request behind a journalKey, "" for another source.
func journalPath(key string) string {
	f := strings.Fields(key)
	if len(f) != 3 || f[0] != "journal" {
		return ""
	}
	return "/services/" + url.PathEscape(f[2]) + "/journal?lines=" + f[1]
}

func (m *Model) journalsPage() *page {
	p := &page{title: func() string { return m.t("sys.journal_tab") }, needs: []string{"services"}}
	p.rows = func() []row {
		return m.serviceList(func(s client.Service) tea.Cmd { return m.push(m.journalPage(s.Name)) })
	}
	return p
}

// journalPage is the log of one service over the whole screen. The texts are
// those of the service; control sequences were removed by the client.
func (m *Model) journalPage(unit string) *page {
	errorsOnly, follow, search := false, true, ""
	key := func() string {
		if errorsOnly || search != "" {
			return journalKey(unit, journalFilter)
		}
		return journalKey(unit, journalLines)
	}
	p := &page{wide: true, hint: "tui.k.journal", needs: []string{key()}}
	p.title = func() string {
		s, _ := m.serviceByName(unit)
		return m.t("sys.journal_tab") + " / " + m.serviceName(s)
	}
	filter := func() []client.Entry {
		j := data[client.Journal](m, key())
		if j == nil {
			return nil
		}
		var out []client.Entry
		for _, e := range j.Entries {
			if errorsOnly && e.Priority > 3 || !strings.Contains(strings.ToLower(e.Message), strings.ToLower(search)) {
				continue
			}
			out = append(out, e)
		}
		return out
	}
	p.right = func() string {
		if m.source(key()).val == nil {
			return ""
		}
		parts := []string{m.n("tui.lines", len(filter()))}
		if errorsOnly {
			parts = append(parts, m.t("tui.errors_only"))
		}
		if search != "" {
			parts = append(parts, m.cut(m.t("tui.quoted", "s", search), 20))
		}
		if follow {
			parts = append(parts, m.t("tui.following"))
		}
		return strings.Join(parts, ", ")
	}
	p.rows = func() []row {
		k := key()
		p.needs, p.also = nil, []string{k}
		if follow || m.source(k).val == nil {
			p.needs, p.also = p.also, nil
		}
		if w := m.waiting(k); w != nil {
			return w
		}
		var rows []row
		day, seen := "", map[string]int{}
		for _, e := range filter() {
			if d := m.day(e.Time); d != day {
				if day != "" {
					rows = append(rows, row{})
				}
				day = d
				rows = append(rows, row{text: d, bold: true})
			}
			id := strconv.FormatInt(e.Time.UnixNano(), 36)
			seen[id]++
			id += fmt.Sprint("-", seen[id])
			sign := " "
			if e.Priority <= 3 {
				sign = bad.sign()
			} else if e.Priority == 4 {
				sign = warn.sign()
			}
			at := e.Time.Local().Format("15:04:05")
			line := at + " " + kit.Pad(m.a(sign), kit.Width(m.a("■"))) + " " + strings.ReplaceAll(e.Message, "\n", " ")
			r := button(id, m.cut(line, minW-2), "tui.k.line", func() tea.Cmd {
				follow = false
				return m.push(m.entryPage(unit, e))
			})
			r.full = line
			rows = append(rows, r)
		}
		if len(rows) == 0 {
			return []row{{text: m.t("sys.journal_empty")}}
		}
		if follow {
			p.focus = rows[len(rows)-1].id // the newest line
		}
		return rows
	}
	p.touched = func() { follow = false }
	p.key = func(k string) (tea.Cmd, bool) {
		switch k {
		case "e":
			errorsOnly = !errorsOnly
		case "f":
			follow = !follow
		case "/":
			return m.push(m.searchPage(search, func(s string) { search = s })), true
		case "up", "pgup", "home", "shift+tab":
			follow = false // the line under the cursor stays there
			return nil, false
		default:
			return nil, false
		}
		p.rows() // what is needed now
		return m.refresh(false), true
	}
	return p
}

// entryPage is one record as a whole.
func (m *Model) entryPage(unit string, e client.Entry) *page {
	return &page{title: func() string { return m.t("sys.journal_tab") + " / " + m.t("tui.entry") }, rows: func() []row {
		s, _ := m.serviceByName(unit)
		rows := m.facts(m.t("tui.service"), m.serviceName(s), m.t("task.when"), m.day(e.Time)+", "+e.Time.Local().Format("15:04:05"))
		return append(append(rows, row{}), m.para(e.Message)...)
	}}
}

func (m *Model) searchPage(now string, set func(string)) *page {
	in := textField("text", "tui.search", false)
	in.In.SetValue(now)
	f := &kit.Form{Fields: []*kit.Field{in}}
	p := &page{title: func() string { return m.t("sys.journal_tab") + " / " + m.t("tui.search") }, form: f}
	p.rows = func() []row {
		find := func() tea.Cmd {
			set(f.Value("text"))
			m.close(p)
			m.page().rows() // what is needed now
			return m.refresh(false)
		}
		rows := m.formRows(f)
		rows[0].act = find
		rows = append(rows, row{})
		rows = append(rows, m.indented(m.t("tui.search_text"))...)
		return append(rows, row{}, button("go", m.t("tui.find"), "tui.k.run", find))
	}
	return p
}
