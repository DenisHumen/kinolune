// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"net/url"
	"slices"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
)

func (m *Model) netKind(t string) string {
	switch t {
	case "ethernet", "802-3-ethernet":
		return m.t("net.kind.ethernet")
	case "wifi", "802-11-wireless":
		return m.t("net.kind.wifi")
	case "bridge":
		return m.t("net.kind.bridge")
	}
	return m.t("net.kind.other")
}

func (m *Model) portState(s string) (level, string) {
	switch s {
	case "activated":
		return ok, m.t("net.st.connected")
	case "disconnected", "unavailable", "unmanaged":
		return off, m.t("net.st." + s)
	case "prepare", "config", "need-auth", "ip-config", "ip-check", "secondaries":
		return warn, m.t("net.st.connecting")
	case "deactivating":
		return warn, m.t("net.st.disconnecting")
	case "failed":
		return bad, m.t("net.st.failed")
	}
	return unknown, m.t("net.st.unknown")
}

func (m *Model) netMethod(s string) string {
	switch s {
	case "auto", "manual", "link-local", "shared", "disabled":
		return m.t("net.method." + strings.ReplaceAll(s, "-", "_"))
	}
	return s
}

func (m *Model) networkPage() *page {
	p := &page{title: func() string { return m.t("tree.network") }, needs: []string{"network", "connections", "firewall", "ssh"}}
	p.rows = func() []row {
		if w := m.waiting("network"); w != nil {
			return w
		}
		n := data[client.Network](m, "network")
		lv := map[string]level{"full": ok, "limited": warn, "portal": warn, "none": bad}[n.Connectivity]
		word := m.t("net.conn.unknown")
		if lv != off {
			word = m.t("net.conn." + n.Connectivity)
		}
		rows := []row{m.state(lv, word), {}, {text: m.t("net.ports"), bold: true}}
		for _, d := range n.Devices {
			lv, word := m.portState(d.State)
			addr := "—"
			if len(d.IPv4) > 0 {
				addr = d.IPv4[0]
			}
			rows = append(rows, row{text: "  " + m.cols(11, lv.sign()+" "+d.Interface, 8, m.netKind(d.Type), 18, addr, m.cut(word, bodyW-39))})
		}
		if len(n.Devices) == 0 {
			rows = append(rows, row{text: "  " + m.t("net.empty")})
		}
		rows = append(rows, m.wifiRows(n)...)
		rows = append(rows, row{}, row{text: m.t("net.saved"), bold: true})
		rows = append(rows, m.savedRows()...)
		rows = append(rows, row{}, row{text: m.t("tui.home_access"), bold: true})
		return append(rows, m.openingRows()...)
	}
	return p
}

// part shows a source that failed or is not there yet in its own place.
func (m *Model) part(key string) []row {
	if e := m.lost(key); e != "" {
		return m.indented(e)
	}
	if m.source(key).val == nil {
		return []row{{text: "  " + m.t("common.loading"), dim: true}}
	}
	return nil
}

func (m *Model) savedRows() []row {
	rows := m.part("connections")
	if rows == nil {
		list := data[client.Connections](m, "connections").Connections
		for _, c := range list {
			lv, word := off, ""
			if c.Active {
				lv, word = ok, m.t("net.active")
			}
			rows = append(rows, button("net:"+c.UUID, m.cols(32, lv.sign()+" "+c.ID, m.cut(word, 20)), "tui.k.open",
				func() tea.Cmd { return m.push(m.connectionPage(c.UUID)) }))
		}
		if len(list) == 0 {
			rows = append(rows, row{text: "  " + m.t("net.saved_empty")})
		}
	}
	return rows
}

// wifiRows is the switch of Wi-Fi, of a server that has it.
func (m *Model) wifiRows(n *client.Network) []row {
	wifi := false
	for _, d := range n.Devices {
		wifi = wifi || d.Type == "wifi"
	}
	switch {
	case !wifi:
	case !n.WirelessHW:
		return m.indented(m.t("net.wifi_hw_off"))
	case n.Wireless:
		return []row{{id: "wifi", text: checkbox(true, m.t("tui.wifi_on")), toggle: func() tea.Cmd {
			return m.push(m.ask(func() string { return m.t("tui.wifi_off_q") },
				func() []string { return []string{m.t("tui.net_down_warn")} },
				func() string { return m.t("net.wifi_off") },
				"PUT", "/network/wireless", map[string]bool{"enabled": false}, func() string { return m.t("common.saved") }))
		}}}
	default:
		return []row{{id: "wifi", text: checkbox(false, m.t("tui.wifi_on")), toggle: func() tea.Cmd {
			return m.change("PUT", "/network/wireless", map[string]bool{"enabled": true}, nil, m.saved)
		}}}
	}
	return nil
}

func (m *Model) saved() tea.Cmd {
	m.say(m.t("common.saved"), false)
	return nil
}

// openingW is the column of the names of openings.
const openingW = 30

// openingPorts are the ports of an opening. firewalld names some of them; the
// names a person knows stand here instead.
func openingPorts(o client.Opening) string {
	known := map[string]string{"cockpit": "9090/tcp", "mdns": "mDNS", "ws-discovery": "WS-Discovery"}
	out := slices.Clone(o.Ports)
	for _, s := range o.Services {
		if known[s] != "" {
			s = known[s]
		}
		out = append(out, s)
	}
	return strings.Join(out, ", ")
}

// openingRows are the services the home network may reach. SSH stands with
// them, but it is more than a port: the server needs a key first.
func (m *Model) openingRows() []row {
	rows := m.part("firewall")
	if rows == nil {
		f := data[client.Firewall](m, "firewall")
		if !f.Running {
			rows = append(rows, m.indented(m.t("fw.not_running"))...)
		}
		for _, o := range f.Openings {
			if o.Name == "ssh" {
				continue
			}
			name := o.Title
			if o.Name == "cockpit" {
				name = m.t("tui.cockpit")
			} else if m.d.Has("fw." + o.Name) {
				name = m.t("fw." + o.Name)
			}
			rows = append(rows, row{id: "fw:" + o.Name, text: checkbox(o.Open, m.cols(openingW, name, openingPorts(o))), toggle: func() tea.Cmd {
				return m.change("PUT", "/firewall/openings/"+url.PathEscape(o.Name), map[string]bool{"open": !o.Open}, nil, m.saved)
			}})
		}
	}
	if x := m.part("ssh"); x != nil {
		return append(rows, x...)
	}
	s := data[client.SSH](m, "ssh")
	return append(rows, row{id: "ssh", text: checkbox(s.Enabled, m.cols(openingW, m.t("tui.ssh"), m.n("tui.keys", s.Keys))), toggle: func() tea.Cmd { return m.push(m.sshPage()) }})
}

// sshPage asks before the way into the server opens or closes.
func (m *Model) sshPage() *page {
	s := data[client.SSH](m, "ssh")
	set := func(on bool, title, text, act string) *page {
		return m.ask(func() string { return m.t(title) }, func() []string { return []string{m.t(text)} }, func() string { return m.t(act) },
			"PUT", "/ssh", map[string]bool{"enabled": on}, func() string { return m.t("common.saved") })
	}
	switch {
	case s.Enabled:
		return set(false, "tui.ssh_off_q", "tui.ssh_off_text", "tui.ssh_off")
	case s.Keys == 0:
		return &page{title: func() string { return m.t("tui.ssh") }, rows: func() []row { return m.para(m.t("tui.ssh_no_keys")) }}
	}
	return set(true, "tui.ssh_on_q", "tui.ssh_on_text", "tui.ssh_on")
}

// connectionPage is a saved network.
func (m *Model) connectionPage(uuid string) *page {
	p := &page{needs: []string{"connections", "network"}}
	find := func() (client.Connection, bool) {
		if cs := data[client.Connections](m, "connections"); cs != nil {
			for _, c := range cs.Connections {
				if c.UUID == uuid {
					return c, true
				}
			}
		}
		return client.Connection{}, false
	}
	p.title = func() string { c, _ := find(); return m.t("tree.network") + " / " + c.ID }
	p.rows = func() []row {
		if w := m.waiting("connections"); w != nil {
			return w
		}
		c, found := find()
		if !found {
			return m.para(m.t("err.not_found"))
		}
		lv, word := off, m.t("net.inactive")
		if c.Active {
			lv, word = ok, m.t("net.active")
		}
		var d client.NetDevice
		if n := data[client.Network](m, "network"); n != nil && c.Device != "" {
			for _, x := range n.Devices {
				if x.Interface == c.Device {
					d = x
				}
			}
		}
		rows := []row{m.state(lv, word), {}}
		rows = append(rows, m.facts(m.t("net.col.kind"), m.netKind(c.Type), m.t("net.col.port"), c.Device,
			"IPv4", m.netMethod(c.Method), m.t("net.col.address"), strings.Join(d.IPv4, ", "),
			m.t("net.gateway"), d.Gateway, m.t("net.kv.dns"), strings.Join(d.DNS, ", "))...)
		rows = append(rows, row{})
		path := "/network/connections/" + url.PathEscape(uuid)
		if !c.Active {
			return append(rows, button("up", m.t("net.up_btn"), "tui.k.run", func() tea.Cmd {
				return m.change("POST", path+"/up", nil, nil, func() tea.Cmd {
					m.say(m.t("tui.net_up", "name", c.ID), false)
					return nil
				})
			}))
		}
		if ch := m.addressChange(); ch.Pending() {
			rows = append(rows, button("change", more(m.t("net.addr.waiting")), "tui.k.open", func() tea.Cmd { return m.push(m.changePage()) }))
		} else if c.Edit {
			rows = append(rows, button("address", more(m.t("net.addr.change")), "tui.k.open", func() tea.Cmd { return m.push(m.addressPage(c, d)) }))
		} else if c.Controller != "" {
			rows = append(append(rows, m.para(m.t("net.addr.port_of", "name", c.Controller))...), row{})
		}
		return append(rows, button("down", more(m.t("net.down")), "tui.k.run", func() tea.Cmd {
			return m.push(m.ask(func() string { return m.t("net.down_named", "name", c.ID) + "?" },
				func() []string { return []string{m.t("tui.net_down_warn")} },
				func() string { return m.t("net.down") }, "POST", path+"/down", nil, func() string { return m.t("tui.net_down", "name", c.ID) }))
		}))
	}
	return p
}
