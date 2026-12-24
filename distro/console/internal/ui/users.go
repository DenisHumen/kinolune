// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"net/url"
	"regexp"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// loginRE is what the server accepts, told before it is asked.
var loginRE = regexp.MustCompile(`^[a-z_][a-z0-9_-]{0,31}$`)

func (m *Model) role(u client.User) string {
	if u.Admin {
		return m.t("tui.role_admin")
	}
	return m.t("tui.role_user")
}

func (m *Model) usersPage() *page {
	p := &page{title: func() string { return m.t("tab.users") }, needs: []string{"users"}}
	p.rows = func() []row {
		if w := m.waiting("users"); w != nil {
			return w
		}
		var rows []row
		for _, u := range data[client.Users](m, "users").Users {
			name := u.Name
			if name == m.c.User() {
				name += " " + m.t("tui.you")
			}
			rows = append(rows, button("user:"+u.Name, m.cols(20, name, 16, m.role(u), m.t("tui.folders")+": "+lower(yesNo(m, u.NAS))), "tui.k.open",
				func() tea.Cmd { return m.push(m.userPage(u.Name)) }))
		}
		rows = append(rows, row{}, button("add", more(m.t("node.user_add")), "tui.k.open", func() tea.Cmd { return m.push(m.addUser()) }), row{})
		return append(rows, m.para(m.t("users.footer"))...)
	}
	return p
}

func (m *Model) userPage(name string) *page {
	p := &page{title: func() string { return m.t("tab.users") + " / " + name }, needs: []string{"users"}}
	p.rows = func() []row {
		if w := m.waiting("users"); w != nil {
			return w
		}
		for _, u := range data[client.Users](m, "users").Users {
			if u.Name != name {
				continue
			}
			rows := m.facts(m.t("users.full_name"), u.FullName, m.t("tui.role"), m.role(u), m.t("users.samba"), yesNo(m, u.NAS))
			rows = append(rows, row{}, button("password", more(m.t("node.user_password")), "tui.k.open", func() tea.Cmd { return m.push(m.passwordPage(u)) }))
			if name == m.c.User() {
				return rows // nobody takes the rights from themselves
			}
			right := m.t("users.grant")
			if u.Admin {
				right = m.t("users.revoke")
			}
			return append(rows,
				button("admin", more(right), "tui.k.open", func() tea.Cmd { return m.push(m.rightsPage(u)) }),
				button("delete", more(m.t("node.user_delete_named", "name", name)), "tui.k.open", func() tea.Cmd { return m.push(m.deletePage(u)) }))
		}
		return m.para(m.t("err.not_found"))
	}
	return p
}

// account is a form about an account: every change needs the administrator's
// password. check tells the first mistake and its field.
type account struct {
	title, act func() string
	intro      func() []string
	fields     []*kit.Field
	check      func(f *kit.Form) (field, text string)
	send       func(f *kit.Form) (method, path string, body map[string]any)
	conflict   string // what a conflict means here, a text key
	field      string // and where it is
	done       func(f *kit.Form) string
	up         int // pages to close afterwards
}

func (m *Model) accountPage(a account) *page {
	f := &kit.Form{Fields: append(a.fields, textField("password", "users.your_password", true))}
	p := &page{title: a.title, form: f, needs: []string{"users"}}
	p.reset = func() {
		for _, x := range f.Fields {
			if x.Kind == kit.Text {
				x.In.SetValue("")
			}
		}
	}
	run := func() tea.Cmd {
		if a.check != nil {
			if field, text := a.check(f); text != "" {
				return m.refuse(p, field, text)
			}
		}
		pw := f.Get("password").In.Value()
		if pw == "" {
			return m.refuse(p, "password", m.t("users.password_required"))
		}
		method, path, body := a.send(f)
		body["admin_password"] = pw
		done := a.done(f)
		return m.changeOr(method, path, body, nil, func() tea.Cmd {
			m.close(p)
			for range a.up {
				m.pop()
			}
			m.say(done, false)
			return nil
		}, func(err error) (tea.Cmd, bool) {
			if client.Code(err) == "conflict" && a.conflict != "" {
				return m.refuse(p, a.field, m.t(a.conflict)), true
			}
			return m.badPassword(p)(err)
		})
	}
	p.rows = func() []row {
		var rows []row
		if a.intro != nil {
			for _, s := range a.intro() {
				rows = append(append(rows, m.para(s)...), row{})
			}
		}
		rows = append(rows, m.formRows(f)...)
		return append(rows, row{}, button("go", a.act(), "tui.k.run", run))
	}
	return p
}

func newPassword() []*kit.Field {
	return []*kit.Field{textField("new", "users.new_password", true), textField("again", "tui.again", true)}
}

func (m *Model) checkPassword(f *kit.Form) (string, string) {
	switch pw := f.Get("new").In.Value(); {
	case len([]rune(pw)) < 8:
		return "new", m.t("users.short_password")
	case pw != f.Get("again").In.Value():
		return "again", m.t("tui.differ")
	}
	return "", ""
}

func userPath(name, more string) string { return "/users/" + url.PathEscape(name) + more }

func (m *Model) addUser() *page {
	full := textField("full", "users.full_name", false)
	full.In.CharLimit = 64
	login := textField("login", "users.login", false)
	login.In.CharLimit = 32
	fields := append([]*kit.Field{login, full}, newPassword()...)
	return m.accountPage(account{
		title:  func() string { return m.t("tab.users") + " / " + m.t("node.user_add") },
		act:    func() string { return m.t("node.user_create") },
		fields: append(fields, &kit.Field{ID: "admin", Label: "tui.role_admin", Kind: kit.Toggle}),
		check: func(f *kit.Form) (string, string) {
			if !loginRE.MatchString(f.Value("login")) {
				return "login", m.t("users.bad_login")
			}
			return m.checkPassword(f)
		},
		send: func(f *kit.Form) (string, string, map[string]any) {
			return "POST", "/users", map[string]any{"username": f.Value("login"), "full_name": f.Value("full"),
				"password": f.Get("new").In.Value(), "admin": f.Get("admin").On}
		},
		conflict: "node.user_exists", field: "login",
		done: func(f *kit.Form) string { return m.t("users.created", "name", f.Value("login")) },
	})
}

func (m *Model) passwordPage(u client.User) *page {
	return m.accountPage(account{
		title:  func() string { return m.t("node.user_password_for", "name", u.Name) },
		act:    func() string { return m.t("node.user_password") },
		fields: newPassword(),
		check:  m.checkPassword,
		send: func(f *kit.Form) (string, string, map[string]any) {
			return "PUT", userPath(u.Name, "/password"), map[string]any{"password": f.Get("new").In.Value()}
		},
		done: func(*kit.Form) string { return m.t("common.saved") },
	})
}

func (m *Model) rightsPage(u client.User) *page {
	word, text := "users.grant", "users.grant_text"
	if u.Admin {
		word, text = "users.revoke", "users.revoke_text"
	}
	return m.accountPage(account{
		title: func() string { return m.t("tab.users") + " / " + u.Name },
		act:   func() string { return m.t(word) },
		intro: func() []string { return []string{m.t(text, "name", u.Name)} },
		send: func(*kit.Form) (string, string, map[string]any) {
			return "PUT", userPath(u.Name, "/admin"), map[string]any{"admin": !u.Admin}
		},
		conflict: "node.user_last_admin", field: "password",
		done: func(*kit.Form) string { return m.t("common.saved") },
	})
}

func (m *Model) deletePage(u client.User) *page {
	act := func() string { return m.t("node.user_delete_named", "name", u.Name) }
	return m.accountPage(account{
		title: func() string { return act() + "?" },
		act:   act,
		intro: func() []string {
			return []string{m.t("tui.delete_text", "name", u.Name), m.t("common.type_to_confirm", "text", u.Name)}
		},
		fields: []*kit.Field{textField("name", "tui.user_name", false)},
		check: func(f *kit.Form) (string, string) {
			if f.Value("name") != u.Name {
				return "name", m.t("common.type_to_confirm", "text", u.Name)
			}
			return "", ""
		},
		send: func(*kit.Form) (string, string, map[string]any) {
			return "DELETE", userPath(u.Name, ""), map[string]any{}
		},
		conflict: "node.user_last_admin", field: "password",
		done: func(*kit.Form) string { return m.t("node.user_deleted", "name", u.Name) },
		up:   1,
	})
}
