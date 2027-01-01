// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"errors"
	"net/url"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// keyAnswer is the answer that carries the recovery key of an encrypted pool
// (DIST-063). The server shows it this one time.
type keyAnswer struct {
	Key string `json:"recovery_key"`
}

// keyRows are the eight groups of a key, two in a line: easy to copy by hand.
func keyRows(key string) []row {
	parts := strings.Split(key, "-")
	var out []row
	for i := 0; i < len(parts); i += 2 {
		line := strings.Join(parts[i:min(i+2, len(parts))], "-")
		if i+2 < len(parts) {
			line += "-"
		}
		out = append(out, row{text: "    " + line, bold: true})
	}
	return out
}

// keyPage shows the key. It goes away when the end of it was typed from the
// person's own note, or with a word about what to do without one.
func (m *Model) keyPage(pool, key string) *page {
	f := &kit.Form{Fields: []*kit.Field{textField("end", "pool.key_type", false)}}
	p := &page{title: func() string { return m.t("bk.key_title") }, form: f}
	p.back = func() tea.Cmd {
		m.close(p)
		m.say(m.t("pool.key_skipped", "name", pool), true)
		return nil
	}
	p.rows = func() []row {
		rows := append(m.para(m.t("pool.key_text")), row{})
		rows = append(append(rows, keyRows(key)...), row{})
		rows = append(append(rows, m.para(m.t("pool.key_warning"))...), row{})
		rows = append(rows, m.formRows(f)...)
		return append(rows, row{}, button("done", m.t("bk.key_done"), "tui.k.run", func() tea.Cmd {
			if !strings.EqualFold(f.Value("end"), key[max(0, len(key)-4):]) {
				return m.refuse(p, "end", m.t("bk.key_wrong"))
			}
			m.close(p)
			m.say(m.t("pool.key_kept", "name", pool), false)
			return nil
		}))
	}
	return p
}

// newKeyPage issues another key: the old one stops working.
func (m *Model) newKeyPage(pool string) *page {
	f := &kit.Form{Fields: []*kit.Field{textField("password", "users.your_password", true)}}
	p := &page{title: func() string { return m.t("bk.renew") }, form: f}
	p.reset = func() { wipe(f, "password") }
	p.rows = func() []row {
		rows := append(m.para(m.t("pool.key_renew_text", "name", pool)), row{})
		rows = append(rows, m.formRows(f)...)
		return append(rows, row{}, button("go", m.t("bk.renew"), "tui.k.run", func() tea.Cmd {
			password := f.Get("password").In.Value()
			if password == "" {
				return m.refuse(p, "password", m.t("users.password_required"))
			}
			out := &keyAnswer{}
			return m.changeOr("POST", "/storage/pools/"+url.PathEscape(pool)+"/recovery-key", map[string]any{"admin_password": password}, out,
				func() tea.Cmd {
					m.close(p)
					return m.push(m.keyPage(pool, out.Key))
				}, func(err error) (tea.Cmd, bool) {
					if cmd, done := m.badPassword(p)(err); done {
						return cmd, true
					}
					var e *client.Error
					if errors.As(err, &e) && e.Status == 409 {
						m.say(m.t("pool.key_renew_later"), true)
						return nil, true
					}
					return nil, false
				})
		}))
	}
	return p
}
