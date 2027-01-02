// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"cmp"
	"math"
	"path"
	"slices"
	"strings"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// poolTrouble says what is wrong with a pool, in one phrase.
func (m *Model) poolTrouble(p client.Pool) string {
	switch {
	case p.Health == nil:
		return m.t("tui.pool_not_mounted")
	case p.Health.State == "rebuilding":
		return m.t("tui.pool_rebuilding")
	case p.Health.State == "checking":
		return m.t("tui.pool_checking")
	case p.Health.State == "changing":
		if p.Health.Change != nil && p.Health.Change.Error != "" {
			return m.t("tui.pool_change_stopped")
		}
		return m.t("tui.pool_changing")
	case p.Health.State == "down":
		return m.t("tui.pool_not_mounted")
	case p.Health.ReadOnly:
		return m.t("tui.pool_read_only")
	}
	return m.t("tui.pool_disk_lost")
}

// poolProblems have words of their own (pool.problem_…).
var poolProblems = []string{"disk_missing", "two_same", "disk_older", "refused", "check_failed"}

// lostMembers are the disks of a pool that have to be replaced.
func lostMembers(p client.Pool) []client.Member {
	var out []client.Member
	if p.Health != nil {
		for _, x := range p.Health.Members {
			if x.State == "failed" || x.State == "missing" {
				out = append(out, x)
			}
		}
	}
	return out
}

// memberName is the disk a member is on, called as everywhere else: sdb, not
// its partition sdb1. Two members of one disk keep the names of the partitions.
func (m *Model) memberName(p client.Pool, x client.Member) string {
	switch {
	case x.Device != "":
		d := m.driveOf(x.Device)
		if d == nil || p.Health != nil && slices.ContainsFunc(p.Health.Members, func(y client.Member) bool {
			return y.Device != "" && y.Device != x.Device && m.driveOf(y.Device) == d
		}) {
			return shortDev(x.Device)
		}
		return driveDev(*d)
	case x.Devid != 0:
		return m.t("tui.member", "n", x.Devid)
	}
	return m.t("pool.unknown_disk")
}

// driveOf is the drive a device (a disk or its partition) is on, nil when it is
// not known.
func (m *Model) driveOf(dev string) *client.Drive {
	ds := data[client.Disks](m, "disks")
	if ds == nil {
		return nil
	}
	for i, d := range ds.Drives {
		if slices.Contains(d.Devices, dev) || slices.ContainsFunc(d.Blocks, func(b client.Block) bool { return b.Device == dev }) {
			return &ds.Drives[i]
		}
	}
	return nil
}

// inPool is the pool a drive belongs to, "" for none.
func (m *Model) inPool(d client.Drive) string {
	st := data[client.Storage](m, "storage")
	if st == nil {
		return ""
	}
	for _, p := range st.Pools {
		if p.UUID != "" && slices.ContainsFunc(d.Blocks, func(b client.Block) bool { return b.UUID == p.UUID }) {
			return p.Label()
		}
		if p.Health != nil && slices.ContainsFunc(p.Health.Members, func(x client.Member) bool {
			return x.Device != "" && slices.Contains(d.Devices, x.Device)
		}) {
			return p.Label()
		}
	}
	for _, a := range st.Archives {
		if slices.ContainsFunc(a.Disks, func(x client.ArchiveDisk) bool {
			return x.UUID != "" && slices.ContainsFunc(d.Blocks, func(b client.Block) bool { return b.UUID == x.UUID })
		}) {
			return a.Label()
		}
	}
	return ""
}

func (m *Model) temp(d client.Drive) string {
	if d.Health.Temp == nil {
		return "—"
	}
	return m.t("disk.temp_c", "n", int(math.Round(*d.Health.Temp)))
}

func (m *Model) driveWord(d client.Drive) string { return m.healthWord(d.Health) }

func (m *Model) healthWord(h client.Health) string {
	if healthLevel(h) == bad {
		return m.t("disk.health.failing")
	}
	return m.word(healthLevel(h))
}

// sick is «▲ Требует внимания» of a disk offered for a pool, "" when there is
// nothing to warn about.
func (m *Model) sick(c client.Candidate) string {
	if lv := healthLevel(c.Health); lv == warn || lv == bad {
		return lv.sign() + " " + m.healthWord(c.Health)
	}
	return ""
}

// sickRow stands under such a disk in a list to choose from.
func (m *Model) sickRow(c client.Candidate) []row {
	if s := m.sick(c); s != "" {
		return []row{{text: "      " + m.cut(s, bodyW-6)}}
	}
	return nil
}

// sickPick warns about the picked disks.
func (m *Model) sickPick(list ...client.Candidate) []row {
	for _, c := range list {
		if m.sick(c) != "" {
			return m.para(warn.sign() + " " + m.t("tui.sick_pick"))
		}
	}
	return nil
}

func (m *Model) storagePage() *page {
	p := &page{title: func() string { return m.t("tree.storage") }, needs: []string{"storage", "disks"}}
	p.rows = func() []row {
		if w := m.waiting("storage", "disks"); w != nil {
			return w
		}
		st, ds := data[client.Storage](m, "storage"), data[client.Disks](m, "disks")
		var rows []row
		for _, op := range m.ops {
			rows = append(rows, row{text: kit.Fit(m.spin()+" "+op.title(), m.elapsed(op.since), bodyW)}, row{})
		}
		for _, x := range st.Pools {
			lv := poolLevel(x)
			size := m.t("tui.pool_not_mounted")
			if x.Size > 0 {
				size = m.bytes(x.Size) + ", " + m.t("pool.used_meta", "p", percent(float64(x.Size-min(x.Free, x.Size)), float64(x.Size)))
			}
			rows = append(rows, button("pool:"+x.Name, m.cols(12, lv.sign()+" "+x.Label(), 18, m.word(lv), size), "tui.k.open",
				func() tea.Cmd { return m.push(m.poolPage(x.Name)) }))
			if lost := len(lostMembers(x)); lost > 0 {
				rows = append(rows, row{text: "    " + m.n("tui.pool_lost", lost), dim: true})
			} else if lv != ok && x.Health != nil {
				rows = append(rows, row{text: "    " + m.poolTrouble(x), dim: true})
			}
		}
		rows = append(rows, m.archiveRows(st)...)
		if len(st.Pools)+len(st.Archives) == 0 {
			rows = append(rows, row{text: m.t("pool.none_short")})
		}
		rows = append(rows, row{}, row{text: m.t("tree.drives"), bold: true})
		for _, d := range ds.Drives {
			rows = append(rows, m.driveRow(st, d)...)
		}
		if len(ds.Drives) == 0 {
			rows = append(rows, row{text: "  " + m.t("disk.none")})
		}
		rows = append(rows, row{})
		if len(st.Disks) == 0 {
			return append(rows, m.indented(m.t("pool.no_disks"))...)
		}
		return append(rows, button("create", more(m.t("pool.create")), "tui.k.open", func() tea.Cmd { return m.push(m.wizard()) }))
	}
	return p
}

// driveRow is a drive: its state and what it is used for, on a second line
// when both do not fit. A disk with files on it is never called free.
func (m *Model) driveRow(st *client.Storage, d client.Drive) []row {
	word := m.driveWord(d)
	use := m.inPool(d)
	i := slices.IndexFunc(st.Disks, func(c client.Candidate) bool { return c.ID == d.ID })
	switch {
	case d.System && use != "": // one disk for everything (DIST-077)
		use = m.t("node.used_system") + ", " + use
	case d.System:
		use = m.t("node.used_system")
	case use != "" || i < 0:
	case st.Disks[i].HasData:
		use = m.t("tui.has_data")
	default:
		use = m.t("tui.disk_free")
	}
	var below []row
	if x := word + ", " + use; use != "" && kit.Width(x) <= bodyW-30 {
		word = x
	} else if use != "" {
		below = []row{{text: "    " + use, dim: true}}
	}
	return append([]row{button("disk:"+d.ID, m.cols(12, driveLevel(d).sign()+" "+driveDev(d), 9, m.bytes(d.Size), 7, m.temp(d), word), "tui.k.open",
		func() tea.Cmd { return m.push(m.drivePage(d.ID)) })}, below...)
}

// layoutName is the scheme in the words of the wizard, with its notation; one
// this program does not know stays as it is.
func (m *Model) layoutName(s string) string {
	if s == "archive" {
		return m.t("pool.goal_archive")
	}
	for _, x := range [][2]string{
		{"btrfs raid1", "pool.goal_mirror"}, {"btrfs raid1c3", "pool.goal_safe"}, {"btrfs single", "pool.layout_single"},
		{"mdadm raid5", "pool.goal_balanced"}, {"mdadm raid6", "pool.goal_safe"},
	} {
		if rest, found := strings.CutPrefix(s, x[0]); found && (rest == "" || rest[0] == '/' || rest[0] == ',') {
			return m.t(x[1]) + " (" + x[0] + ")"
		}
	}
	return s
}

func (m *Model) findPool(name string) (client.Pool, bool) {
	if st := data[client.Storage](m, "storage"); st != nil {
		for _, p := range st.Pools {
			if p.Name == name {
				return p, true
			}
		}
	}
	return client.Pool{}, false
}

// changing says how far a change of a pool is. It is made in the web admin.
func (m *Model) changing(c client.PoolChange) []row {
	switch c.Error {
	case "":
	case "no_room":
		return m.indented(m.t("poolact.stopped_no_room"))
	default:
		return m.indented(m.t("poolact.stopped"))
	}
	rows := m.indented(m.t("poolact.running"))
	phase := c.Phase
	if c.Back {
		phase = "back"
	}
	if slices.Contains([]string{"convert", "remove", "spread", "grow", "back"}, phase) {
		rows = append(rows, m.indented(m.t("poolact.phase_"+phase))...)
	}
	if c.Progress >= 0 {
		rows = append(rows, row{text: "  " + kit.Bar(c.Progress, 24, 0) + " " + percent(c.Progress, 1)})
	}
	return rows
}

func (m *Model) poolPage(name string) *page {
	title := func() string {
		if x, found := m.findPool(name); found {
			return m.t("tree.storage") + " / " + x.Label()
		}
		return m.t("tree.storage") + " / " + name
	}
	p := &page{title: title, needs: []string{"storage", "disks", "notices"}}
	p.rows = func() []row {
		if w := m.waiting("storage"); w != nil {
			return w
		}
		x, found := m.findPool(name)
		if !found {
			return m.para(m.t("pool.not_found", "name", name))
		}
		lv, lost := poolLevel(x), lostMembers(x)
		rows := []row{m.state(lv, m.word(lv))}
		if x.Health != nil && x.Health.FolderAway {
			rows = append(rows, m.indented(m.t("pool.folder_away"))...)
		}
		if x.Health != nil {
			for _, d := range x.Health.Old {
				rows = append(rows, m.indented(m.t("pool.old_disk", "model", cmp.Or(d.Model, d.Device), "serial", cmp.Or(d.Serial, "—"), "size", m.bytes(d.Size)))...)
			}
		}
		switch {
		case x.Health != nil && slices.Contains(poolProblems, x.Health.Problem):
			rows = append(rows, m.indented(m.t("pool.problem_"+x.Health.Problem))...)
		case x.Health != nil && x.Health.State == "checking":
			rows = append(rows, m.indented(m.t("pool.checking_text"))...)
		case x.Health != nil && x.Health.State == "changing" && x.Health.Change != nil:
			rows = append(rows, m.changing(*x.Health.Change)...)
		case len(lost) > 0:
			if x.Health.Interrupted {
				rows = append(rows, m.indented(m.t("pool.replace_interrupted"))...)
			}
			if x.Health.ReadOnly {
				rows = append(rows, m.indented(m.t("pool.read_only"))...)
			} else {
				rows = append(rows, m.indented(m.t("notice.raid_degraded.text"))...)
			}
		case x.Health != nil && x.Health.ReadOnly:
			rows = append(rows, m.indented(m.t("pool.read_only_back"))...)
		case x.Health != nil && x.Health.OneCopy && x.Health.State != "rebuilding":
			rows = append(rows, m.indented(m.t("pool.one_copy"))...)
		case x.Health != nil && x.Health.State == "rebuilding":
			text := m.t("pool.health_rebuilding")
			if x.Health.Rebuild >= 0 {
				text = kit.Bar(x.Health.Rebuild, 24, 0) + " " + m.t("pool.rebuild", "p", percent(x.Health.Rebuild, 1))
			}
			rows = append(rows, row{text: "  " + text})
		case !x.Mounted:
			rows = append(rows, m.indented(m.t("pool.not_mounted_text"))...)
		case x.Health == nil:
			rows = append(rows, m.indented(m.t("pool.no_health"))...)
		}
		rows = append(rows, row{})
		used, free, crypt := "", "", ""
		if x.Encrypted {
			crypt = m.t("pool.encrypted")
		}
		if x.System {
			rows = append(append(rows, m.para(m.t("pools.system_text"))...), row{})
		}
		if x.Size > 0 {
			u := x.Size - min(x.Free, x.Size)
			used, free = m.usedOf(u, x.Size)+" ("+percent(float64(u), float64(x.Size))+")", m.bytes(x.Free)
		}
		rows = append(rows, m.facts(m.t("pool.layout"), m.layoutName(x.Layout), m.t("pool.used"), used, m.t("pool.free"), free, m.t("pool.encryption"), crypt)...)
		if x.Health != nil && len(x.Health.Members) > 0 {
			rows = append(rows, row{}, row{text: m.t("tui.pool_disks"), bold: true})
			for _, d := range x.Health.Members {
				rows = append(rows, m.memberRow(x, d))
			}
		}
		switch {
		case len(lost) == 0:
		case len(data[client.Storage](m, "storage").Disks) == 0:
			rows = append(append(rows, row{}), m.para(m.t("pool.replace_need_disk"))...)
		default:
			rows = append(rows, row{}, button("replace", more(m.t("pool.replace")), "tui.k.open", func() tea.Cmd { return m.push(m.replacePage(name)) }))
		}
		if x.Encrypted && !x.System {
			rows = append(rows, row{}, button("key", more(m.t("bk.renew")), "tui.k.open", func() tea.Cmd { return m.push(m.newKeyPage(name)) }))
		}
		return append(rows, m.noticeRows(func(n client.Notice) bool {
			return strings.HasPrefix(n.Code, "raid_") && path.Base(n.Params["array"]) == name
		})...)
	}
	return p
}

func (m *Model) memberRow(p client.Pool, d client.Member) row {
	lv := map[string]level{"ok": ok, "failed": bad, "missing": bad, "rebuilding": warn, "spare": off}[d.State]
	word := d.State
	switch d.State {
	case "ok":
		word = m.t("pool.member_ok")
	case "failed", "missing", "rebuilding", "spare":
		word = m.t("pool.member_state_" + d.State)
	}
	errs := ""
	if d.State != "missing" {
		errs = m.t("tui.errors", "n", m.num(float64(d.Errors), 0))
	}
	return row{text: "  " + m.cols(13, lv.sign()+" "+m.memberName(p, d), 18, word, errs)}
}

// problemText is a SMART problem in words.
func (m *Model) problemText(code string, d client.Drive) string {
	n := "—"
	if d.Health.BadSectors != nil {
		n = m.num(float64(*d.Health.BadSectors), 0)
	}
	switch code {
	case "smart-failing", "attributes-failing", "selftest-failed", "bad-sectors", "hot":
		return m.t("disk.problem."+strings.ReplaceAll(code, "-", "_"), "n", n, "t", m.temp(d))
	}
	if what, found := strings.CutPrefix(code, "nvme-critical:"); found {
		if key := "disk.problem.nvme_" + what; m.d.Has(key) {
			what = m.t(key)
		}
		return m.t("disk.problem.nvme", "what", what)
	}
	return m.t("disk.problem.other", "code", code)
}

func (m *Model) driveKind(d client.Drive) string {
	switch {
	case d.Rotation > 0:
		return m.t("disk.kind_hdd") + ", " + m.t("disk.rpm", "n", d.Rotation)
	case d.Rotation < 0:
		return m.t("disk.kind_hdd")
	case d.Bus == "usb" && d.Removable:
		return m.t("disk.kind_flash")
	}
	return m.t("disk.kind_ssd")
}

func (m *Model) driveByID(id string) (client.Drive, bool) {
	if ds := data[client.Disks](m, "disks"); ds != nil {
		for _, d := range ds.Drives {
			if d.ID == id {
				return d, true
			}
		}
	}
	return client.Drive{}, false
}

func (m *Model) drivePage(id string) *page {
	p := &page{needs: []string{"disks", "storage", "notices"}}
	p.title = func() string {
		name := id
		if d, found := m.driveByID(id); found {
			name = driveDev(d)
		}
		return m.t("tree.storage") + " / " + name
	}
	p.rows = func() []row {
		if w := m.waiting("disks"); w != nil {
			return w
		}
		d, found := m.driveByID(id)
		if !found {
			return m.para(m.t("disk.not_found"))
		}
		lv := driveLevel(d)
		rows := []row{m.state(lv, m.driveWord(d))}
		for _, c := range d.Health.Problems {
			rows = append(rows, m.indented(m.problemText(c, d))...)
		}
		if lv == unknown {
			rows = append(rows, m.indented(m.t("disk.no_data_text"))...)
		}
		hours := ""
		if d.Health.Hours != nil {
			hours = m.t("tui.hours", "n", m.num(float64(*d.Health.Hours), 0))
		}
		rows = append(rows, row{})
		rows = append(rows, m.facts(
			m.t("disk.model"), driveModel(d), m.t("disk.serial"), d.Serial,
			m.t("disk.size"), m.bytes(d.Size)+", "+m.driveKind(d),
			m.t("tui.temp"), m.temp(d), m.t("tui.worked"), hours,
			m.t("disk.in_storage"), m.inPool(d))...)
		rows = append(rows, row{}, row{text: m.t("tab.partitions"), bold: true})
		some := false
		for _, b := range d.Blocks {
			if b.FSType == "" && b.Usage == "" {
				continue // the disk itself
			}
			some = true
			rows = append(rows, m.blockRow(b))
		}
		if !some {
			rows = append(rows, row{text: "  " + m.t("disk.no_partitions")})
		}
		if lv == warn || lv == bad {
			rows = append(rows, row{})
			rows = append(rows, m.para(m.t("disk.replace_advice"))...)
		}
		return append(rows, m.noticeRows(func(n client.Notice) bool {
			return n.Code == "disk_smart" && slices.ContainsFunc(append([]string{d.ID}, d.Devices...), func(x string) bool {
				return shortDev(x) == shortDev(n.Params["disk"])
			})
		})...)
	}
	return p
}

// blockRow is a partition; Enter connects or disconnects the ones the server
// allows to.
func (m *Model) blockRow(b client.Block) row {
	dev := shortDev(b.Device)
	state := m.t("tui.not_mounted")
	if len(b.MountPoints) > 0 {
		state = b.MountPoints[0]
	}
	fs := b.FSType
	if fs == "" {
		fs = b.Usage
	}
	r := row{text: m.cols(12, dev, 7, fs, 14, b.Label, m.cut(state, bodyW-35))}
	switch {
	case b.Mountable:
		r.id, r.verb = "block:"+dev, "tui.k.mount"
		r.act = func() tea.Cmd {
			var out struct {
				MountPoint string `json:"mount_point"`
			}
			return m.change("POST", "/disks/"+dev+"/mount", nil, &out, func() tea.Cmd {
				m.say(m.t("disk.mounted", "p", out.MountPoint), false)
				return nil
			})
		}
	case b.Unmountable:
		r.id, r.verb = "block:"+dev, "tui.k.unmount"
		r.act = func() tea.Cmd {
			return m.push(m.ask(func() string { return m.t("disk.unmount_title", "d", dev) },
				func() []string { return []string{m.t("disk.unmount_text")} },
				func() string { return m.t("disk.unmount") },
				"POST", "/disks/"+dev+"/unmount", nil,
				func() string { return m.t("disk.unmounted", "d", dev) }))
		}
	default:
		r.text = "  " + r.text
	}
	return r
}
