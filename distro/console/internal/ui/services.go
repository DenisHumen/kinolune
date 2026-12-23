// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"net/url"
	"strconv"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
)

func (m *Model) serviceName(s client.Service) string {
	if key := "svc.name." + s.Name; m.d.Has(key) {
		return m.t(key)
	}
	return s.Title
}

func (m *Model) serviceWord(s client.Service) string {
	switch {
	case s.LoadState == "not-found":
		return m.t("svc.missing")
	case s.ActiveState == "active":
		return m.t("svc.running")
	case s.ActiveState == "failed":
		return m.t("tui.st.bad")
	case s.ActiveState == "activating", s.ActiveState == "reloading":
		return m.t("svc.starting")
	case s.ActiveState == "deactivating":
		return m.t("svc.stopping")
	}
	return m.t("svc.inactive")
}

func (m *Model) serviceState(s client.Service) row { return m.state(serviceLevel(s), m.serviceWord(s)) }

func (m *Model) servicesPage() *page {
	p := &page{title: func() string { return m.t("tree.services") }, needs: []string{"services"}}
	p.rows = func() []row {
		return m.serviceList(func(s client.Service) tea.Cmd { return m.push(m.servicePage(s.Name)) })
	}
	return p
}

// serviceList is the rows of the services; the journal starts with it too.
func (m *Model) serviceList(open func(client.Service) tea.Cmd) []row {
	if w := m.waiting("services"); w != nil {
		return w
	}
	var rows []row
	for _, s := range data[client.Services](m, "services").Services {
		rows = append(rows, button(s.Name, m.cols(36, serviceLevel(s).sign()+" "+m.serviceName(s), m.serviceWord(s)), "tui.k.open",
			func() tea.Cmd { return open(s) }))
	}
	if len(rows) == 0 {
		return []row{{text: m.t("svc.none")}}
	}
	return rows
}

func (m *Model) serviceByName(name string) (client.Service, bool) {
	if sv := data[client.Services](m, "services"); sv != nil {
		for _, s := range sv.Services {
			if s.Name == name {
				return s, true
			}
		}
	}
	return client.Service{Name: name, Title: name}, false
}

func (m *Model) servicePage(name string) *page {
	p := &page{needs: []string{"services"}}
	p.title = func() string {
		s, _ := m.serviceByName(name)
		return m.t("tree.services") + " / " + m.serviceName(s)
	}
	restart := func() tea.Cmd {
		path := "/services/" + url.PathEscape(name) + "/restart"
		s, _ := m.serviceByName(name)
		done := func() string { return m.t("sys.restarted", "name", m.serviceName(s)) }
		if name == "alpha-admin.service" {
			// This program lives on that service: the session ends with it.
			return m.push(m.ask(func() string { return m.t("tui.restart_q", "name", m.serviceName(s)) },
				func() []string { return []string{m.t("tui.restart_admin")} },
				func() string { return m.t("sys.restart") }, "POST", path, nil, done))
		}
		return m.change("POST", path, nil, nil, func() tea.Cmd { m.say(done(), false); return nil })
	}
	p.rows = func() []row {
		if w := m.waiting("services"); w != nil {
			return w
		}
		s, found := m.serviceByName(name)
		if !found {
			return m.para(m.t("svc.not_found"))
		}
		rows := []row{m.serviceState(s)}
		if s.Result != "" && s.Result != "success" {
			word := s.Result
			if key := "svc.result." + strings.ReplaceAll(s.Result, "-", "_"); m.d.Has(key) {
				word = m.t(key)
			}
			rows = append(rows, m.indented(m.t("svc.kv.result")+": "+word)...)
		}
		enabled := s.UnitFileState
		switch s.UnitFileState {
		case "enabled", "enabled-runtime":
			enabled = m.t("svc.yes")
		case "disabled":
			enabled = m.t("svc.no")
		case "static", "masked":
			enabled = m.t("svc." + s.UnitFileState)
		}
		since := ""
		if s.Since != nil {
			since = m.when(*s.Since)
		}
		rows = append(rows, row{})
		rows = append(rows, m.facts(m.t("svc.col.unit"), s.Name, m.t("svc.kv.enabled"), enabled,
			m.t("svc.col.since"), since, m.t("svc.col.restarts"), strconv.Itoa(s.Restarts))...)
		rows = append(rows, row{})
		if s.Restartable {
			label := m.t("sys.restart")
			if name == "alpha-admin.service" {
				label = more(label)
			}
			rows = append(rows, button("restart", label, "tui.k.run", restart))
		}
		return append(rows, button("journal", m.t("sys.open_log"), "tui.k.open", func() tea.Cmd { return m.push(m.journalPage(name)) }))
	}
	return p
}
