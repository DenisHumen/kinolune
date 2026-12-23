// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"slices"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
)

func (m *Model) sharesPage() *page {
	p := &page{title: func() string { return m.t("tree.shares") }, needs: []string{"sharing", "services"}}
	set := func(key string, on bool) func() tea.Cmd {
		return func() tea.Cmd {
			return m.change("PUT", "/sharing", map[string]bool{key: on}, nil, func() tea.Cmd {
				m.say(m.t("common.saved"), false)
				return nil
			})
		}
	}
	address := func(who, where string) row { return row{text: "  " + m.cols(14, who, where)} }
	p.rows = func() []row {
		if w := m.waiting("sharing"); w != nil {
			return w
		}
		var rows []row
		if sv := data[client.Services](m, "services"); sv != nil {
			if i := slices.IndexFunc(sv.Services, func(s client.Service) bool { return s.Name == "smb.service" }); i >= 0 {
				if smb := sv.Services[i]; serviceLevel(smb) == bad {
					rows = append(rows, m.state(bad, m.t("tui.share_failed")), row{})
					rows = append(rows, m.serviceActions(smb)...)
				} else {
					rows = append(rows, m.serviceState(smb))
				}
				rows = append(rows, row{})
			}
		}
		sh := data[client.Sharing](m, "sharing")
		for i, s := range sh.Shares {
			if i > 0 {
				rows = append(rows, row{})
			}
			name := s.Name
			if m.d.Has("share.name." + name) {
				name = m.t("share.name." + name)
			}
			rows = append(rows, row{text: name, bold: true})
			tm := s.Name == "TimeMachine"
			if !tm {
				rows = append(rows, address("Windows", `\\`+m.info.Hostname+`\`+s.Name))
			}
			if !tm || sh.TimeMachine {
				who := m.t("tui.mac_phone")
				if tm {
					who = "Mac"
				}
				rows = append(rows, address(who, "smb://"+m.info.Hostname+".local/"+s.Name))
			}
			switch {
			case s.Name == "Media":
				rows = append(rows, row{id: "guest", text: checkbox(sh.MediaGuestRead, m.t("tui.share_guest")), toggle: set("media_guest_read", !sh.MediaGuestRead)})
			case tm:
				rows = append(rows, row{id: "tm", text: checkbox(sh.TimeMachine, m.t("tui.share_tm")), toggle: set("time_machine", !sh.TimeMachine)})
			}
		}
		if len(sh.Shares) == 0 {
			rows = append(rows, row{text: m.t("share.none")})
		}
		return rows
	}
	return p
}
