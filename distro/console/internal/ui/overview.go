// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"cmp"
	"path"
	"slices"
	"strconv"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// problem is something the overview sends the person to.
type problem struct {
	level level
	text  string
	open  func() tea.Cmd
	sec   int
}

func poolLevel(p client.Pool) level {
	if p.Health != nil {
		switch p.Health.State {
		case "ok":
			return ok
		case "down":
			return bad
		case "degraded", "rebuilding", "checking", "changing":
			return warn
		}
		return unknown
	}
	if !p.Mounted {
		return bad
	}
	return ok
}

func driveLevel(d client.Drive) level { return healthLevel(d.Health) }

func healthLevel(h client.Health) level {
	switch h.Status {
	case "ok":
		return ok
	case "warning":
		return warn
	case "failing":
		return bad
	}
	return unknown
}

// serviceLevel: a stopped service is not a problem, a failed one is.
func serviceLevel(s client.Service) level {
	switch s.ActiveState {
	case "active":
		return ok
	case "failed":
		return bad
	case "activating", "reloading", "deactivating":
		return warn
	}
	return off
}

func shortDev(s string) string { return strings.TrimPrefix(s, "/dev/") }

// driveDev is the kernel name of a drive (sdb).
func driveDev(d client.Drive) string {
	if len(d.Devices) == 0 {
		return ""
	}
	return shortDev(d.Devices[0])
}

func driveModel(d client.Drive) string {
	if d.Vendor != "" && !strings.HasPrefix(d.Model, d.Vendor) {
		return d.Vendor + " " + d.Model
	}
	return d.Model
}

// problems is what needs the person, the worst first. The same rules as in
// the web interface: a SMART notice about a drive that is already listed, or
// a RAID one about a listed pool, is not a second problem.
func (m *Model) problems() []problem {
	var out []problem
	pools, drives := map[string]bool{}, map[string]bool{}
	if st := data[client.Storage](m, "storage"); st != nil {
		for _, p := range st.Pools {
			lv := poolLevel(p)
			if lv != warn && lv != bad {
				continue
			}
			pools[p.Name] = true
			out = append(out, problem{lv, m.t("tui.pool_problem", "name", p.Label(), "what", m.poolTrouble(p)),
				func() tea.Cmd { return m.goTo(secStorage, m.poolPage(p.Name)) }, secStorage})
		}
		for _, a := range st.Archives {
			lv := archiveLevel(a)
			if lv != warn && lv != bad {
				continue
			}
			pools[a.Name] = true
			out = append(out, problem{lv, m.t("tui.archive_problem", "name", a.Label(), "what", m.archiveWord(a)),
				func() tea.Cmd { return m.goTo(secStorage, m.archivePage(a.Name)) }, secStorage})
		}
	}
	if ds := data[client.Disks](m, "disks"); ds != nil {
		for _, d := range ds.Drives {
			lv := driveLevel(d)
			if lv != warn && lv != bad {
				continue
			}
			for _, x := range append([]string{d.ID}, d.Devices...) {
				drives[shortDev(x)] = true
			}
			text := m.t("tui.disk_wearing", "disk", driveDev(d))
			if lv == bad {
				text = m.t("tui.disk_failing", "disk", driveDev(d))
			}
			out = append(out, problem{lv, text, func() tea.Cmd { return m.goTo(secStorage, m.drivePage(d.ID)) }, secStorage})
		}
	}
	if sv := data[client.Services](m, "services"); sv != nil {
		for _, s := range sv.Services {
			if serviceLevel(s) == bad {
				out = append(out, problem{bad, m.t("tui.service_failed", "name", m.serviceName(s)),
					func() tea.Cmd { return m.goTo(secServices, m.servicePage(s.Name)) }, secServices})
			}
		}
	}
	if n := data[client.Network](m, "network"); n != nil && slices.Contains([]string{"none", "limited", "portal"}, n.Connectivity) {
		out = append(out, problem{warn, m.t("net.conn." + n.Connectivity), func() tea.Cmd { return m.goTo(secNetwork, nil) }, secNetwork})
	}
	for _, n := range m.unread() {
		lv := noticeLevel(n)
		if lv != warn && lv != bad ||
			n.Code == "disk_smart" && drives[shortDev(n.Params["disk"])] ||
			strings.HasPrefix(n.Code, "raid_") && pools[path.Base(n.Params["array"])] {
			continue
		}
		title, _ := m.noticeWords(n)
		out = append(out, problem{lv, title, func() tea.Cmd { return m.push(m.noticePage(n.ID)) }, secOverview})
	}
	// After the troubles: an update can wait.
	if u := data[client.Update](m, "update"); u != nil && u.Update.Available != nil {
		out = append(out, problem{warn, m.t("tui.update_ready", "v", u.Update.Available.Name()),
			func() tea.Cmd { return m.goTo(secUpdates, nil) }, secUpdates})
	}
	slices.SortStableFunc(out, func(a, b problem) int { return int(b.level) - int(a.level) })
	if m.addressChange().Pending() {
		// First, though nothing is broken: it does not wait longer than a minute.
		out = slices.Insert(out, 0, problem{warn, m.t("net.addr.waiting"), func() tea.Cmd { return m.goTo(secNetwork, m.changePage()) }, secNetwork})
	}
	return out
}

// sectionLevel is the sign of a section in the menu.
func (m *Model) sectionLevel(sec int) level {
	lv := off
	if sec == secOverview {
		return lv
	}
	for _, p := range m.problems() {
		if p.sec == sec {
			lv = max(lv, p.level)
		}
	}
	return lv
}

func noticeLevel(n client.Notice) level {
	switch n.Level {
	case "critical":
		return bad
	case "warning":
		return warn
	}
	return ok
}

func (m *Model) unread() []client.Notice {
	var out []client.Notice
	if ns := data[client.Notices](m, "notices"); ns != nil {
		for _, n := range ns.Notices {
			if !n.Read {
				out = append(out, n)
			}
		}
	}
	return out
}

// noticeWords are the title and the text of a notice.
func (m *Model) noticeWords(n client.Notice) (string, string) {
	p := func(k string) string {
		if v := n.Params[k]; v != "" {
			return v
		}
		return "—"
	}
	switch n.Code {
	case "disk_smart":
		text := m.t("node.n_smart_text")
		if msg := n.Params["message"]; msg != "" {
			text += "\n" + msg
		}
		return m.t("node.n_smart_title", "model", shortDev(p("disk"))), text
	case "space_low", "space_full":
		free := p("free")
		if b, err := strconv.ParseUint(n.Params["free_bytes"], 10, 64); err == nil {
			free = m.bytes(b)
		}
		share := p("percent")
		if f, err := strconv.ParseFloat(share, 64); err == nil {
			share = percent(f, 100)
		}
		if n.Params["path"] == "/var" { // the part of the system: nothing in a storage makes room there
			return m.t("node.n_system_space_title"), m.t("node.n_system_space_text", "percent", share, "free", free)
		}
		return m.t("tui.space_title", "name", p("path")), m.t("node.n_space_text", "percent", share, "free", free)
	case "scrub_errors":
		return m.t("notice.scrub_errors.title", "pool", p("pool")), m.t("node.n_scrub_text", "errors", p("errors"))
	case "raid_disk_failed", "raid_degraded", "raid_rebuilt":
		return m.t("notice."+n.Code+".title", "array", p("array")), m.t("notice."+n.Code+".text", "disk", shortDev(p("disk")))
	case "snapshot_failed", "snapshots_pruned", "snapshots_floor", "mass_change", "pool_full_of_files", "clock_wrong", "backup_key_waits", "no_reserve", "pool_change",
		"disk_check_failed", "spare_used", "spare_failed",
		"ups_on_battery", "ups_power_back", "ups_shutdown", "ups_battery_old", "ups_lost", "stopped_hard", "crashed",
		"archive_degraded", "archive_held", "archive_failed", "archive_lost",
		"backup_failed", "backup_stale", "backup_check_failed", "backup_disk_done", "restore_done", "restore_failed":
		// Versions of files and backups (DIST-027).
		var vals []any
		for _, k := range []string{"pool", "percent", "count", "files", "now", "last", "name", "where", "charge", "minutes", "disk"} {
			vals = append(vals, k, p(k))
		}
		text := m.t("notice."+n.Code+".text", vals...)
		if e := cmp.Or(n.Params["error"], n.Params["reason"]); e != "" {
			text += "\n" + e
		}
		return m.t("notice."+n.Code+".title", vals...), text
	}
	return m.t("node.n_other"), n.Code
}

func (m *Model) overviewPage() *page {
	p := &page{title: func() string { return m.t("tab.summary") },
		needs: []string{"system", "history", "notices", "storage", "disks", "services", "update", "network"}}
	p.rows = func() []row {
		if w := m.waiting("system"); w != nil {
			return w
		}
		rows := m.attention()
		rows = append(rows, row{})
		s := data[client.System](m, "system")
		load := 0.0
		if s.CPUs > 0 {
			load = s.Load[0] / float64(s.CPUs)
		}
		if h := data[client.History](m, "history"); h != nil && len(h.Points) > 0 {
			load = h.Points[len(h.Points)-1].CPU
		}
		gauge := func(name string, part, whole float64, tail string) {
			rows = append(rows, row{text: m.cols(12, name, 7, percent(part, whole), 18, kit.Gauge(part/whole, 16), tail)})
		}
		gauge(m.t("node.cpu"), load, 1, m.n("node.cores", s.CPUs))
		if s.MemTotal > 0 {
			used := s.MemTotal - min(s.MemFree, s.MemTotal)
			gauge(m.t("node.memory"), float64(used), float64(s.MemTotal), m.usedOf(used, s.MemTotal))
		}
		if st := data[client.Storage](m, "storage"); st != nil {
			for _, x := range st.Pools {
				if x.Size > 0 {
					gauge(x.Label(), float64(x.Size-min(x.Free, x.Size)), float64(x.Size), m.t("tui.free", "v", m.bytes(x.Free)))
				}
			}
			for _, x := range st.Archives {
				if x.Size > 0 {
					gauge(x.Label(), float64(x.Size-min(x.Free, x.Size)), float64(x.Size), m.t("tui.free", "v", m.bytes(x.Free)))
				}
			}
		}
		rows = append(rows, row{})
		rows = append(rows, m.facts(
			m.t("node.uptime"), m.duration(time.Duration(s.Uptime)*time.Second),
			m.t("net.col.address"), m.o.Addr(),
			m.t("tui.web"), "https://"+s.Hostname+".local")...)
		// The ones that ask for something are above, or on the page of their
		// disk or pool.
		return append(rows, m.noticeRows(func(n client.Notice) bool { return noticeLevel(n) == ok })...)
	}
	return p
}

// noticeRows are the unread notices that match, under their title.
func (m *Model) noticeRows(match func(client.Notice) bool) []row {
	var rows []row
	for _, n := range m.unread() {
		if !match(n) {
			continue
		}
		if rows == nil {
			rows = []row{{}, {text: m.t("notice.title"), bold: true}}
		}
		title, _ := m.noticeWords(n)
		rows = append(rows, button("n"+n.ID, m.cols(37, noticeLevel(n).sign()+" "+title, m.when(n.Last)), "tui.k.open",
			func() tea.Cmd { return m.push(m.noticePage(n.ID)) }))
	}
	return rows
}

// attention is the top of the overview: what to do, or that all is well.
func (m *Model) attention() []row {
	list := m.problems()
	if len(list) > 0 {
		rows := []row{{text: m.t("tui.attention", "n", len(list)), bold: true}}
		for i, x := range list {
			rows = append(rows, button("p"+strconv.Itoa(i), x.level.sign()+" "+x.text, "tui.k.open", x.open))
		}
		return rows
	}
	// «В порядке» only when everything has answered, the last time too.
	for _, k := range menuSources {
		switch s := m.source(k); {
		case s.err != nil:
			return []row{m.state(unknown, m.word(unknown))}
		case s.val == nil:
			return []row{{text: m.t("common.loading"), dim: true}}
		}
	}
	return []row{m.state(ok, m.word(ok))}
}

// noticePage is one notice; hiding it is the only change.
func (m *Model) noticePage(id string) *page {
	p := &page{title: func() string { return m.t("tab.summary") + " / " + m.t("notice.title") }, needs: []string{"notices", "disks"}}
	p.rows = func() []row {
		if w := m.waiting("notices"); w != nil {
			return w
		}
		for _, n := range m.unread() {
			if n.ID != id {
				continue
			}
			title, text := m.noticeWords(n)
			rows := m.para(noticeLevel(n).sign() + " " + title)
			for i := range rows {
				rows[i].bold = true
			}
			rows = append(rows, m.indented(text)...)
			rows = append(rows, row{}, row{text: m.when(n.Last), dim: true}, row{})
			return append(rows, button("hide", m.t("notice.read"), "tui.k.run", func() tea.Cmd {
				return m.change("POST", "/notices/"+n.ID+"/read", nil, nil, func() tea.Cmd {
					m.close(p)
					return nil
				})
			}))
		}
		return []row{{text: m.t("node.notices_none")}}
	}
	return p
}
