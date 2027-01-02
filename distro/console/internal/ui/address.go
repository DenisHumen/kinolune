// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// addressChange is the new address on trial or the last one, nil without.
func (m *Model) addressChange() *client.AddressChange {
	if n := data[client.Network](m, "network"); n != nil {
		return n.Change
	}
	return nil
}

// addressPage is the form of the address of an active network. It starts with
// what the port has now, so that a fixed address takes one change.
func (m *Model) addressPage(c client.Connection, d client.NetDevice) *page {
	now := c.IPv4
	if now.Method != "manual" {
		now = client.IPv4{Method: "auto", Prefix: 24, Gateway: d.Gateway, DNS: d.DNS}
		for _, full := range d.IPv4 {
			if slices.Contains(c.IPv4.Extra, full) {
				continue
			}
			addr, prefix, _ := strings.Cut(full, "/")
			now.Address = addr
			if n, err := strconv.Atoi(prefix); err == nil {
				now.Prefix = n
			}
			break
		}
	}
	method := &kit.Field{ID: "method", Label: "net.col.ipv4", Kind: kit.Choice, Opts: make([]string, 2)}
	if now.Method == "manual" {
		method.Sel = 1
	}
	v6 := &kit.Field{ID: "ipv6", Label: "tui.ipv6", Kind: kit.Choice}
	v6s := []string{"auto", "disabled"}
	if i := slices.Index(v6s, c.V6); i >= 0 {
		v6.Sel = i
	} else {
		v6s = append(v6s, "") // a setting this form does not have stays
		v6.Sel = 2
	}
	v6.Opts = make([]string, len(v6s))
	text := func(id, label, value string, w int) *kit.Field {
		f := textField(id, label, false)
		f.In.Width = w
		f.In.SetValue(value)
		f.Show = func() bool { return method.Sel == 1 }
		return f
	}
	f := &kit.Form{Fields: []*kit.Field{method,
		text("address", "net.col.address", now.Address, 16), text("prefix", "net.addr.prefix", strconv.Itoa(now.Prefix), 4),
		text("gateway", "net.gateway", now.Gateway, 16), text("dns", "net.kv.dns", strings.Join(now.DNS, ", "), 34), v6}}
	p := &page{title: func() string { return m.t("tree.network") + " / " + m.t("net.addr.title") }, form: f}
	settings := func() map[string]any {
		v4 := map[string]any{"method": "auto"}
		if method.Sel == 1 {
			// Not a number: 0, which the server refuses by its name.
			prefix, _ := strconv.Atoi(strings.TrimPrefix(f.Value("prefix"), "/"))
			v4 = map[string]any{"method": "manual", "address": f.Value("address"), "prefix": prefix, "gateway": f.Value("gateway"),
				"dns": strings.FieldsFunc(f.Value("dns"), func(r rune) bool { return unicode.IsSpace(r) || r == ',' || r == ';' })}
		}
		body := map[string]any{"ipv4": v4}
		if v := v6s[v6.Sel]; v != "" {
			body["ipv6"] = v
		}
		return body
	}
	next := func() tea.Cmd {
		return m.guarded(question{method: "PUT", path: "/network/connections/" + url.PathEscape(c.UUID) + "/address", body: settings(),
			title: func() string { return m.t("net.addr.q") },
			texts: func() []string {
				first := m.t("net.addr.q_auto")
				if method.Sel == 1 {
					first = m.t("net.addr.q_manual", "address", f.Value("address"))
				}
				out := []string{first, m.t("net.addr.q_work"), m.t("net.addr.q_after")}
				if !m.o.Kiosk {
					out = append(out, m.t("tui.net_reach"))
				}
				return out
			},
			ok:    func() string { return m.t("net.addr.try") },
			after: func() tea.Cmd { return m.goTo(secNetwork, m.changePage()) },
			refused: func(err error) (tea.Cmd, bool) {
				field := map[string]string{"address_invalid": "address", "address_taken": "address", "prefix_invalid": "prefix",
					"gateway_invalid": "gateway", "dns_invalid": "dns", "dns_required": "dns"}[client.Code(err)]
				if field == "" {
					return nil, false
				}
				return m.refuse(p, field, m.errText(err)), true
			}})
	}
	p.rows = func() []row {
		method.Opts[0], method.Opts[1] = m.t("net.method.auto"), m.t("net.method.manual")
		v6.Opts[0], v6.Opts[1] = m.t("net.addr.v6_auto"), m.t("net.method.disabled")
		if len(v6.Opts) > 2 {
			v6.Opts[2] = m.t("net.addr.v6_keep")
		}
		rows := append(m.formRows(f), row{})
		if method.Sel == 1 {
			rows = append(append(rows, m.para(m.t("net.addr.manual_hint"))...), row{})
		}
		// What this form does not change is told, not lost.
		if len(c.IPv4.Extra) > 0 {
			rows = append(rows, m.para(m.t("net.addr.extra", "list", strings.Join(c.IPv4.Extra, ", ")))...)
		}
		if c.IPv4.Method == "auto" && len(c.IPv4.DNS) > 0 {
			rows = append(rows, m.para(m.t("net.addr.own_dns", "list", strings.Join(c.IPv4.DNS, ", ")))...)
		}
		rows = append(rows, m.para(m.t("net.addr.intro"))...)
		return append(rows, row{}, button("next", m.t("tui.next"), "tui.k.next", next))
	}
	return p
}

// changePage is the trial of a new address: the countdown, the way to the
// server and the two ends.
func (m *Model) changePage() *page {
	p := &page{title: func() string { return m.t("tree.network") + " / " + m.t("net.addr.new") }, needs: []string{"network"}}
	seen := false
	p.rows = func() []row {
		if w := m.waiting("network"); w != nil {
			return w
		}
		c := m.addressChange()
		if c == nil {
			return m.para(m.t("err.address_not_pending"))
		}
		at := func(a string) string { return "https://" + a }
		name := ""
		if m.info.Hostname != "" {
			name = at(m.info.Hostname + ".local")
		}
		switch {
		case c.State == "kept":
			rows := []row{m.state(ok, m.t("net.addr.kept")), {}}
			rows = append(rows, m.facts(m.t("net.col.address"), c.Address, m.t("net.col.port"), c.Device, m.t("tui.web"), at(c.Address), "", name)...)
			return append(append(rows, row{}), m.para(m.t("net.addr.cert"))...)
		case c.State == "failed":
			return []row{m.state(warn, m.t("net.addr.returned")), {}, {text: m.t("net.addr.failed")}}
		case !c.Pending():
			rows := append([]row{m.state(off, m.t("net.addr.returned")), {}}, m.facts(m.t("net.col.address"), c.Previous, m.t("net.col.port"), c.Device)...)
			return append(append(rows, row{}), m.para(m.t("tui.addr_returned"))...)
		}
		left := max(0, c.Expires-int(m.o.Now().Sub(m.source("network").good)/time.Second))
		var rows []row
		switch {
		case c.Ready:
			rows = []row{m.state(warn, m.t("net.addr.new")+": "+c.Address)}
		case c.State == "applying":
			rows = []row{{text: m.spin() + " " + m.t("net.addr.applying"), bold: true}}
		default:
			rows = []row{{text: m.spin() + " " + m.t("net.addr.not_ready", "port", c.Device), bold: true}}
		}
		rows = append(rows, row{})
		rows = append(rows, m.para(m.t("net.addr.left", "s", left))...)
		if c.Ready {
			rows = append(append(rows, row{}), m.para(m.t("net.addr.how", "url", at(c.Address)))...)
		}
		if c.Ready && len(c.Checks) > 0 {
			rows = append(rows, row{})
			for _, x := range c.Checks {
				if x.What == "router" && x.State == "checking" && x.Address == "" {
					continue // DHCP has only just answered
				}
				lv, s := unknown, m.t("net.addr."+x.What+"_wait", "address", x.Address)
				switch x.State {
				case "ok":
					lv, s = ok, m.t("net.addr."+x.What+"_ok", "address", x.Address)
				case "silent", "none":
					lv, s = warn, m.t("net.addr."+x.What+"_"+x.State, "address", x.Address)
				}
				rows = append(rows, m.para(lv.sign()+" "+s)...)
			}
		}
		rows = append(rows, row{})
		if c.Ready {
			if !seen && c.Works() {
				// It is what the person waits for, so it is chosen; but a key
				// may still be held. Without a router or names the person
				// chooses: a network without internet is a network too.
				seen, p.born, p.confirm = true, m.o.Now(), true
				p.focus = "keep"
			} else if p.focus == "" {
				p.focus = "revert"
			}
			rows = append(rows, button("keep", m.t("net.addr.keep"), "tui.k.run", func() tea.Cmd {
				return m.change("POST", "/network/address-change/confirm", nil, nil, func() tea.Cmd { return nil })
			}))
		}
		return append(rows, button("revert", m.t("net.addr.revert"), "tui.k.run", func() tea.Cmd {
			return m.change("DELETE", "/network/address-change", nil, nil, func() tea.Cmd { return nil })
		}))
	}
	return p
}
