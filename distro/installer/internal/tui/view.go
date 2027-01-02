// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/charmbracelet/lipgloss"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/install"
)

// The look is that of the management in the terminal (distro/console,
// docs/design/console-tui-spec.md): one column of 80 cells in the middle, no
// frames, the focus is the inverted row, colour only on the status signs,
// which always have words beside them.
const column = 80

// View implements tea.Model: header, body, message line and key hints,
// exactly m.h lines of at most m.w columns.
func (m *Model) View() string {
	cw := m.width()
	var body []string
	keys := ""
	switch {
	case m.quitOpen:
		body, keys = m.viewQuit(cw), tr(m.lang, "keys.quit")
	case m.scr == scrLang:
		body, keys = m.viewLang(cw), tr(m.lang, "keys.list")
		if m.opt.BIOS {
			keys = tr(m.langIdx, "keys.bios")
		}
	case m.scr == scrDisk:
		body, keys = m.viewDisk(cw), tr(m.lang, "keys.disk")
	case m.scr == scrLayout || m.scr == scrHost || m.scr == scrUser || m.scr == scrNet || m.scr == scrDesk:
		body, keys = m.viewForm(cw), m.formKeys()
	case m.scr == scrSummary:
		body, keys = m.viewSummary(cw), tr(m.lang, "keys.confirm")
	case m.scr == scrProgress:
		body, keys = m.viewProgress(cw), tr(m.lang, "keys.wait")
		if m.tasks != nil && !m.opt.DryRun {
			keys = tr(m.lang, "keys.tasks")
			if m.showLog {
				keys = tr(m.lang, "keys.log")
			}
		}
	case m.scr == scrDone:
		body, keys = m.viewDone(cw), tr(m.lang, "keys.menu")
	case m.scr == scrKey:
		body, keys = m.viewKey(cw), tr(m.lang, "keys.key")
	case m.scr == scrSave:
		body, keys = m.viewSave(cw), tr(m.lang, "keys.save")
	}

	name := "Kinolune OS "
	if m.desktop() {
		name += "Desktop "
	}
	left := name + m.opt.Version + "  " + tr(m.lang, "app")
	right := ""
	if o := m.order(); slices.Contains(o, m.scr) && !m.quitOpen && !m.opt.BIOS {
		right = tr(m.lang, "step", slices.Index(o, m.scr)+1, len(o))
	}
	lines := []string{kit.Title.Render(kit.Fit(left, right, cw)), ""}
	var msg []string
	if m.msg != "" {
		msg = warning(m.msg, cw)
		msg = msg[:min(len(msg), 3)]
		if m.scr == scrSummary && !m.quitOpen {
			// The line to type in stays on the screen.
			msg = msg[:min(len(msg), max(1, m.room()+1-len(body)))]
		}
	}
	// A message of one line has a line of its own, a longer one takes the end
	// of the body.
	free := m.h - 2 - max(1, len(msg))
	lines = append(lines, body[:min(len(body), free-2)]...)
	for len(lines) < free {
		lines = append(lines, "")
	}
	if len(msg) == 0 {
		msg = []string{""}
	}
	lines = append(lines, msg...)
	lines = append(lines, strings.Repeat("─", cw), kit.Truncate(keys, cw))
	margin := strings.Repeat(" ", (m.w-cw)/2)
	for i, l := range lines {
		if l = kit.Truncate(l, cw); l != "" {
			l = margin + l
		}
		if m.opt.Console {
			l = kit.Console(l)
		}
		lines[i] = l
	}
	return strings.Join(lines, "\n")
}

// room is the number of lines for the body.
func (m *Model) room() int { return m.h - 5 }

// row is a line that can be chosen: the one in focus is marked and inverted.
func row(sel bool, s string, cw int) string {
	s = kit.Marker(sel) + s
	if sel {
		return kit.Focus.Render(kit.Pad(kit.Truncate(s, cw), cw))
	}
	return s
}

// inputRow is the same around a text field: the field draws a cursor itself,
// and the inversion stops before it.
func inputRow(label, field string) string {
	head := kit.Focus.Render(kit.Marker(true) + label)
	if label != "" {
		head += "  "
	}
	return head + "[" + field + "]"
}

func attention(s string) string { return kit.SignWarn.Render("▲") + " " + s }
func bad(s string) string       { return kit.SignBad.Render("■") + " " + kit.Title.Render(s) }
func good(s string) string      { return kit.SignOK.Render("●") + " " + kit.Title.Render(s) }

// warning is attention over several lines.
func warning(s string, cw int) []string {
	out := kit.Wrap(s, cw-2)
	for i, l := range out {
		out[i] = "  " + kit.Title.Render(l)
	}
	out[0] = attention(strings.TrimPrefix(out[0], "  "))
	return out
}

func serial(d disks.Disk) string {
	s := strings.ReplaceAll(d.MaskedSerial(), "…", "...")
	if s == "" {
		return ""
	}
	return "S/N " + s
}

// --- screens -------------------------------------------------------------

func (m *Model) viewLang(cw int) []string {
	out := []string{kit.Title.Render(tr(m.langIdx, "lang.title")), ""}
	for i, l := range Languages {
		out = append(out, row(i == m.langIdx, l.Name, cw))
	}
	out = append(out, "")
	if m.opt.BIOS {
		out = append(out, bad(tr(m.langIdx, "bios.title")))
		out = append(out, kit.Wrap(tr(m.langIdx, "bios.why"), cw)...)
		out = append(out, "")
		out = append(out, kit.Wrap(tr(m.langIdx, "bios.do"), cw)...)
		for _, k := range []string{"bios.pc", "bios.proxmox", "bios.virtualbox"} {
			for i, l := range kit.Wrap(tr(m.langIdx, k), cw-2) {
				out = append(out, []string{"- ", "  "}[min(i, 1)]+l)
			}
		}
		return out
	}
	out = append(out, kit.Wrap(tr(m.langIdx, "lang.intro"), cw)...)
	out = append(out, m.viewWeb(cw)...)
	if m.opt.DryRun {
		out = append(out, "", good(tr(m.langIdx, "sum.dryrun")))
	}
	return out
}

// viewWeb: where the page of the installer is and its PIN (DIST-021).
func (m *Model) viewWeb(cw int) []string {
	if m.web == nil {
		return nil
	}
	out := []string{""}
	switch {
	case m.web.Phase == "installing":
		return append(out, kit.Wrap(tr(m.langIdx, "web.installing"), cw)...)
	case m.web.Phase == "done":
		return append(out, kit.Wrap(tr(m.langIdx, "web.done"), cw)...)
	case len(m.web.Addresses) == 0:
		return append(out, kit.Wrap(tr(m.langIdx, "web.nonet"), cw)...)
	}
	out = append(out, tr(m.langIdx, "web.title"))
	for i, a := range m.web.Addresses {
		if i == 3 {
			break
		}
		out = append(out, "  https://"+a)
	}
	out = append(out, "  "+kit.Title.Render(tr(m.langIdx, "web.pin", spaced(m.web.PIN))))
	return append(out, kit.Wrap(tr(m.langIdx, "web.warn"), cw)...)
}

// spaced splits a PIN in the middle: it is read from one screen and typed on
// another.
func spaced(pin string) string {
	if len(pin) != 6 {
		return pin
	}
	return pin[:3] + " " + pin[3:]
}

func (m *Model) viewDisk(cw int) []string {
	out := []string{kit.Title.Render(tr(m.lang, "disk.title"))}
	out = append(out, kit.Wrap(tr(m.lang, "disk.intro"), cw)...)
	out = append(out, "")
	if m.diskErr != nil {
		out = append(out, bad(tr(m.lang, "disk.error", m.diskErr.Error())))
	}
	if len(m.cands) == 0 {
		out = append(out, kit.Wrap(tr(m.lang, "disk.none", m.units(disks.FormatDecimal(disks.DefaultMinSize))), cw)...)
	}
	var wModel, wSize, wKind, wPath int
	for _, d := range m.cands {
		wModel = max(wModel, min(lipgloss.Width(d.Model), 28))
		wSize = max(wSize, lipgloss.Width(m.units(d.SizeString())))
		wKind = max(wKind, lipgloss.Width(d.KindLabel()))
		wPath = max(wPath, lipgloss.Width(d.Path))
	}
	// At most 6 rows, scrolled around the selection.
	first := 0
	if m.diskIdx >= 6 {
		first = m.diskIdx - 5
	}
	for i := first; i < len(m.cands) && i < first+6; i++ {
		d := m.cands[i]
		mark := " "
		if d.HasData() {
			mark = "▲"
		}
		text := mark + " " + kit.Pad(kit.Truncate(d.Model, 28), wModel) + "  " +
			strings.Repeat(" ", wSize-lipgloss.Width(m.units(d.SizeString()))) + m.units(d.SizeString()) + "  " +
			kit.Pad(d.KindLabel(), wKind) + "  " + kit.Pad(d.Path, wPath)
		if s := serial(d); s != "" {
			text += "  " + s
		}
		text = strings.TrimRight(text, " ")
		if i != m.diskIdx {
			text = strings.Replace(text, "▲", kit.SignWarn.Render("▲"), 1)
		}
		out = append(out, row(i == m.diskIdx, text, cw))
	}
	if len(m.cands) > 0 {
		d := m.cands[m.diskIdx]
		out = append(out, "")
		if d.HasData() || len(d.Findings) > 0 {
			out = append(out, attention(tr(m.lang, "disk.erase")+" "+d.Path))
			out = append(out, m.findingLines(d, 3, cw)...)
		} else {
			out = append(out, kit.SignOK.Render("●")+" "+tr(m.lang, "disk.empty")+": "+d.Path)
		}
	}
	if len(m.blocked) > 0 {
		out = append(out, "", tr(m.lang, "disk.excluded"))
		virtual := 0
		for _, b := range m.blocked {
			if b.disk.ExcludeReason == disks.ExcludeVirtual {
				virtual++
				continue
			}
			out = append(out, kit.Dim.Render("  "+b.disk.Model+" "+m.units(b.disk.SizeString())+" "+b.disk.Path+": "+b.reason))
		}
		if virtual > 0 {
			out = append(out, kit.Dim.Render("  "+tr(m.lang, "disk.virtual", virtual)))
		}
	}
	return out
}

func (m *Model) findingLines(d disks.Disk, limit, cw int) []string {
	var out []string
	for i, f := range telling(d.Findings) {
		if i == limit {
			out = append(out, "  "+tr(m.lang, "disk.more", len(d.Findings)-limit))
			break
		}
		if f.Kind == disks.FindingKinolune {
			for _, l := range kit.Wrap(findingText(m.lang, f), cw-2) {
				out = append(out, "  "+kit.Title.Render(l))
			}
			continue
		}
		out = append(out, "  "+findingText(m.lang, f))
	}
	return out
}

// telling puts first what a person knows the disk by (Windows, file systems, arrays):
// the partition table and the EFI partition are on every disk with a system, and only
// the first lines are shown (BUG-933).
func telling(in []disks.Finding) []disks.Finding {
	var first, last []disks.Finding
	for _, f := range in {
		if f.Kind == disks.FindingPartitionTable || f.Kind == disks.FindingEFISystem {
			last = append(last, f)
		} else {
			first = append(first, f)
		}
	}
	return append(first, last...)
}

var formTitles = map[screen][2]string{
	scrLayout: {"layout.title", "layout.intro"},
	scrHost:   {"host.title", "host.intro"},
	scrUser:   {"user.title", "user.intro"},
	scrNet:    {"net.title", "net.intro"},
	scrDesk:   {"desk.title", "desk.intro"},
}

func (m *Model) viewForm(cw int) []string {
	t := formTitles[m.scr]
	out := []string{kit.Title.Render(m.text(t[0]))}
	out = append(out, kit.Wrap(m.text(t[1]), cw)...)
	out = append(out, "")
	f := m.forms[m.scr]
	text := func(k string) string { return m.text(k) }
	labelW := f.LabelWidth(text)
	for i, x := range f.Visible() {
		sel := i == f.Focus
		switch line := x.Row(sel, text(x.Label), labelW); {
		case sel && x.Kind == kit.Text:
			out = append(out, inputRow(kit.Pad(text(x.Label), labelW), kit.Pad(x.In.View(), x.In.Width)))
		case sel:
			out = append(out, kit.Focus.Render(kit.Pad(kit.Truncate(line, cw), cw)))
		default:
			out = append(out, line)
		}
	}
	out = append(out, "")
	switch m.scr {
	case scrLayout:
		out = append(out, m.layoutText())
		if m.tpm {
			out = append(out, kit.Wrap(tr(m.lang, "layout.crypt_help"), cw)...)
		} else {
			out = append(out, kit.Wrap(tr(m.lang, "layout.notpm"), cw)...)
		}
	case scrUser:
		if m.base().User.PasswordHash != "" {
			out = append(out, kit.Wrap(tr(m.lang, "user.keep"), cw)...)
		}
		out = append(out, kit.Wrap(tr(m.lang, "user.rules", MinPasswordLen), cw)...)
		if m.opt.Console {
			out = append(out, kit.Wrap(tr(m.lang, "user.layout"), cw)...)
		}
	case scrDesk:
		if strings.Contains(m.keyboards[f.Get("keyboard").Sel], ",") {
			out = append(out, tr(m.lang, "desk.switch"))
		}
	case scrNet:
		if slices.ContainsFunc(m.ifaces, func(x Iface) bool { return x.Carrier }) {
			out = append(out, kit.Wrap(m.text("net.cable_help"), cw)...)
		} else {
			out = append(out, warning(m.text("net.cable_help"), cw)...)
		}
	}
	return out
}

// formKeys are the keys of the field in focus.
func (m *Model) formKeys() string {
	f := m.forms[m.scr]
	switch f.Visible()[f.Focus].Kind {
	case kit.Toggle:
		return tr(m.lang, "keys.form_toggle")
	case kit.Choice:
		return tr(m.lang, "keys.form_choice")
	}
	return tr(m.lang, "keys.form_text")
}

func (m *Model) layoutText() string {
	if m.target == nil {
		return ""
	}
	a := m.buildAnswers()
	if !a.Disk.DataPartition {
		return tr(m.lang, "layout.whole", m.units(m.target.SizeString()))
	}
	rest := uint64(0)
	if used := install.ESPSize + install.BootSize + uint64(max(a.Disk.RootSizeGiB, 0))*install.GiB; m.target.Size > used {
		rest = m.target.Size - used
	}
	return tr(m.lang, "layout.split", a.Disk.RootSizeGiB, m.units(disks.FormatDecimal(rest)), a.Disk.DataPool)
}

func (m *Model) netText(a *answers.Answers) string {
	n := a.Network
	s := tr(m.lang, "net.dhcp")
	if n.Mode == answers.NetworkStatic {
		s = tr(m.lang, "sum.static", n.Address, n.Gateway, strings.Join(n.DNS, ", "))
	}
	iface := tr(m.lang, "net.any")
	if n.Interface != "" {
		iface = tr(m.lang, "sum.on", n.Interface)
	}
	return s + ", " + iface
}

// channelText: where the updates come from. The address of the image is there
// only when it is not the usual one.
func (m *Model) channelText(a *answers.Answers) string {
	switch {
	case a.Image.Target != answers.ImageRepo(m.opt.Edition)+":"+a.Image.Channel:
		return tr(m.lang, "sum.channel", a.Image.Channel, a.Image.Target)
	case a.Image.Channel == "stable":
		return tr(m.lang, "sum.channel_stable")
	}
	return tr(m.lang, "sum.channel_default", a.Image.Channel)
}

func (m *Model) viewSummary(cw int) []string {
	a, d := m.final, m.target
	rows := [][2]string{
		{"sum.disk", strings.TrimSuffix(d.Model+", "+m.units(d.SizeString())+", "+d.Path+", "+serial(*d), ", ")},
		{"sum.layout", m.layoutText()},
		{"sum.host", a.Hostname},
		{"sum.user", strings.TrimSpace(a.User.Name + " " + paren(a.User.FullName))},
		{"sum.net", m.netText(a)},
		{"sum.updates", m.channelText(a)},
		{"sum.lang", Languages[m.lang].Name},
	}
	if a.Disk.Encrypt {
		rows = slices.Insert(rows, 2, [2]string{"sum.crypt", tr(m.lang, "sum.crypt_on")})
	} else if m.desktop() && !m.tpm { // the screen that says so is not there
		rows = slices.Insert(rows, 2, [2]string{"sum.crypt", tr(m.lang, "sum.crypt_notpm")})
	}
	if m.desktop() {
		rows[len(rows)-1][1] += "; " + KeyboardText(a.Keyboard) + "; " + a.Timezone
		at := slices.IndexFunc(rows, func(r [2]string) bool { return r[0] == "sum.net" })
		rows = slices.Insert(rows, at, [2]string{"sum.start", m.startText(a)})
	}
	labelW := 0
	for _, r := range rows {
		labelW = max(labelW, lipgloss.Width(m.text(r[0])))
	}
	out := []string{kit.Title.Render(tr(m.lang, "sum.title")), ""}
	for _, r := range rows {
		for i, l := range kit.Wrap(r[1], cw-labelW-2) {
			label := ""
			if i == 0 {
				label = m.text(r[0])
			}
			out = append(out, kit.Dim.Render(kit.Pad(label, labelW))+"  "+l)
		}
	}
	out = append(out, "")
	if m.opt.DryRun {
		out = append(out, good(tr(m.lang, "sum.dryrun")))
	} else {
		out = append(out, warning(tr(m.lang, "sum.wipe", d.Path), cw)...)
		out = append(out, m.findingLines(*d, 2, cw)...)
	}
	out = append(out, "", tr(m.lang, "sum.confirm", d.Name))
	out = append(out, inputRow("", kit.Pad(m.confirm.View(), m.confirm.Width)))
	return out
}

func paren(s string) string {
	if s == "" {
		return ""
	}
	return "(" + s + ")"
}

func (m *Model) elapsed() string {
	return dur(m.now.Sub(m.started))
}

func (m *Model) viewProgress(cw int) []string {
	title := tr(m.lang, "prog.title")
	if m.opt.DryRun {
		title = tr(m.lang, "prog.dry")
	}
	out := []string{kit.Title.Render(title), ""}
	if m.tasks != nil && !m.opt.DryRun && !m.showLog {
		return append(out, m.viewTasks(cw)...)
	}
	step := m.stepLine
	if step == "" {
		step = "..."
	}
	out = append(out, kit.Title.Render(kit.Truncate(step, cw)), tr(m.lang, "prog.elapsed", m.elapsed()), "")
	room := m.room() - len(out) - 2
	out = append(out, m.tail(room, cw)...)
	if m.opt.LogPath != "" {
		for len(out) < m.room()-1 {
			out = append(out, "")
		}
		out = append(out, kit.Dim.Render(tr(m.lang, "prog.log", m.opt.LogPath)))
	}
	return out
}

// Column widths of the task list (DIST-034): it fits the 80x24 console.
const (
	taskName = 28
	taskBar  = 24
)

// nowMs is the screen time in milliseconds since the installation started.
func (m *Model) nowMs() int64 { return m.now.Sub(m.started).Milliseconds() }

// viewTasks draws one line per task with its bar, like pacman, and the
// total bar with the time left on top.
func (m *Model) viewTasks(cw int) []string {
	now := max(m.nowMs(), m.tasks.Last)
	name := min(taskName, max(cw-taskBar-16, 10))
	total := m.tasks.Overall(now)
	line := "  " + kit.Pad(tr(m.lang, "prog.total"), name) + " " + bar(total, taskBar, now) + " " + percent(total)
	if m.tasks.Failed() == nil {
		line += "  " + tr(m.lang, "prog.left", dur(m.tasks.Remaining(now)))
	}
	out := []string{kit.Title.Render(kit.Truncate(line, cw)), "  " + tr(m.lang, "prog.elapsed", m.elapsed()), ""}
	for _, k := range m.tasks.Tasks {
		text := kit.Pad(tr(m.lang, "task."+string(k.ID)), name)
		if k.State != install.Pending {
			f := k.Fraction()
			text += " " + bar(f, taskBar, now) + " " + percent(f) + " " + fmt.Sprintf("%6s", dur(k.Elapsed(now)))
		}
		switch k.State {
		case install.Running:
			text = kit.Title.Render("► " + text)
		case install.Finished:
			text = kit.SignOK.Render("●") + " " + text
		case install.Failed:
			text = kit.SignBad.Render("■") + " " + kit.Title.Render(text)
		default:
			text = kit.Dim.Render("○ " + text)
		}
		out = append(out, kit.Truncate(text, cw))
		if detail := m.taskDetail(k); detail != "" {
			out = append(out, kit.Truncate("  "+detail, cw))
		}
	}
	if m.opt.LogPath != "" {
		// Below the title and its blank line (viewProgress).
		for len(out) < m.room()-1-2 {
			out = append(out, "")
		}
		out = append(out, kit.Dim.Render(kit.Truncate(tr(m.lang, "prog.log", m.opt.LogPath), cw)))
	}
	return out
}

// taskDetail is the second line of the running or failed task: amounts,
// speed and time left of the copy, the error of a failed task.
func (m *Model) taskDetail(k *install.Task) string {
	switch {
	case k.State == install.Failed:
		return k.Error
	case k.State != install.Running || !k.Bytes:
		return ""
	case k.Total > 0 && k.Speed > 0:
		eta, _ := k.ETA()
		return tr(m.lang, "prog.copy", m.units(size(k.Done)), m.units(size(k.Total)), m.units(speed(k.Speed)), dur(eta))
	case k.Done > 0:
		return tr(m.lang, "prog.written", m.units(size(k.Done)), m.units(speed(k.Speed)))
	}
	return ""
}

// bar is a solid one; an unknown amount (f < 0) is a block that runs back and
// forth with the time now (ms).
func bar(f float64, w int, now int64) string {
	if f >= 0 {
		return kit.Gauge(f, w)
	}
	const block = 4
	at := int(now/250) % (2 * (w - block))
	at = min(at, 2*(w-block)-at)
	return strings.Repeat("░", at) + strings.Repeat("█", block) + strings.Repeat("░", w-block-at)
}

func percent(f float64) string {
	if f < 0 {
		return "     "
	}
	return fmt.Sprintf("%3d %%", int(f*100))
}

// dur is 3:05, from an hour on 1:03:05: the same in all languages.
func dur(d time.Duration) string {
	s := int(d.Round(time.Second) / time.Second)
	if s >= 3600 {
		return fmt.Sprintf("%d:%02d:%02d", s/3600, s/60%60, s%60)
	}
	return fmt.Sprintf("%d:%02d", s/60, s%60)
}

var unitNames = strings.NewReplacer(".", ",", "kB", "КБ", "MB", "МБ", "GB", "ГБ", "TB", "ТБ", "B", "Б")

// units writes a size ("1.4 GB") the way the management does: "1,4 ГБ".
func units(lang int, s string) string {
	if Languages[lang].Code == "en" {
		return s
	}
	return unitNames.Replace(s)
}

func (m *Model) units(s string) string { return units(m.lang, s) }

// speed is a write speed: 8.5 MB, 120 MB (the "/s" is in the text).
func speed(v float64) string {
	if v >= 1e6 && v < 100e6 {
		return fmt.Sprintf("%.1f MB", v/1e6)
	}
	return size(int64(v))
}

// size is a decimal size for amounts and speeds: 612 MB, 1.4 GB.
func size(n int64) string {
	switch {
	case n >= 1e9:
		return fmt.Sprintf("%.1f GB", float64(n)/1e9)
	case n >= 1e6:
		return fmt.Sprintf("%d MB", n/1e6)
	case n >= 1e3:
		return fmt.Sprintf("%d kB", n/1e3)
	}
	return fmt.Sprintf("%d B", n)
}

func (m *Model) tail(n, cw int) []string {
	if n <= 0 {
		return nil
	}
	lines := m.logLines
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = kit.Dim.Render(kit.Truncate(l, cw))
	}
	return out
}

func (m *Model) menuLines() []string {
	var out []string
	for i, a := range m.menu {
		out = append(out, row(i == m.menuIdx, tr(m.lang, "act."+a), min(m.w, column)))
	}
	return out
}

// AdminURL is where the admin panel of the installed system answers; Desktop
// has none.
func AdminURL(a *answers.Answers) string {
	if a.Desktop() {
		return ""
	}
	return "https://" + a.Hostname + ".local"
}

func (m *Model) viewDone(cw int) []string {
	var out []string
	switch {
	case m.err != nil:
		out = append(out, bad(tr(m.lang, "fail.title")), "")
		out = append(out, kit.Wrap(tr(m.lang, "fail.advice"), cw)...)
		out = append(out, "")
		if m.tasks != nil {
			if k := m.tasks.Failed(); k != nil {
				out = append(out, tr(m.lang, "fail.task", tr(m.lang, "task."+string(k.ID))))
			}
		}
		raw := kit.Wrap(m.err.Error(), cw)
		out = append(out, raw[:min(len(raw), 3)]...)
		out = append(out, "", tr(m.lang, "fail.partial"))
		out = append(out, m.tail(2, cw)...)
		if m.opt.LogPath != "" {
			out = append(out, tr(m.lang, "prog.log", m.opt.LogPath))
		}
	case m.opt.DryRun:
		out = append(out, good(tr(m.lang, "done.dry")), "", tr(m.lang, "done.dry1"), "")
		out = append(out, m.tail(m.room()-len(out)-len(m.menu)-2, cw)...)
	default:
		a := m.final
		if m.desktop() {
			out = append(out, good(tr(m.lang, "done.title")), "", tr(m.lang, "done.next"))
			for _, l := range []string{tr(m.lang, "done.n1"), tr(m.lang, "done.start_"+a.Start), tr(m.lang, "done.password", a.User.Name), tr(m.lang, "done.wifi")} {
				out = append(out, kit.Hang(l, cw)...)
			}
			out = append(out, "", tr(m.lang, "prog.elapsed", m.elapsed()))
			break
		}
		url := AdminURL(a)
		if a.Network.Mode == answers.NetworkStatic {
			url += " (https://" + strings.SplitN(a.Network.Address, "/", 2)[0] + ")"
		}
		out = append(out, good(tr(m.lang, "done.title")), "", tr(m.lang, "done.next"))
		out = append(out, kit.Hang(tr(m.lang, "done.n1"), cw)...)
		out = append(out, kit.Hang(tr(m.lang, "done.n2", url), cw)...)
		for _, l := range kit.Wrap(tr(m.lang, "done.n2b"), cw-3) {
			out = append(out, "   "+l)
		}
		out = append(out, kit.Hang(tr(m.lang, "done.n3", a.User.Name), cw)...)
		out = append(out, "", tr(m.lang, "prog.elapsed", m.elapsed()))
	}
	out = append(out, "")
	return append(out, m.menuLines()...)
}

func (m *Model) viewSave(cw int) []string {
	out := []string{kit.Title.Render(tr(m.lang, "save.title"))}
	out = append(out, kit.Wrap(tr(m.lang, "save.intro"), cw)...)
	if _, hashed := m.SavedAnswers(); hashed {
		out = append(out, tr(m.lang, "save.hash"))
	} else {
		out = append(out, warning(tr(m.lang, "save.plain"), cw)...)
	}
	out = append(out, "")
	usb := 0
	for i, t := range m.saves {
		var text string
		if t.Device == "" {
			text = tr(m.lang, "save.local", t.Path)
		} else {
			usb++
			text = strings.Join(strings.Fields(fmt.Sprintf("%s %s %s %s (%s)", t.Device, quote(t.Label), t.FSType,
				m.units(disks.FormatDecimal(t.Size)), t.Disk)), " ")
		}
		out = append(out, row(i == m.saveIdx, text, cw))
	}
	if usb == 0 {
		out = append(out, "", tr(m.lang, "save.none"))
	}
	return out
}

func quote(s string) string {
	if s == "" {
		return ""
	}
	return fmt.Sprintf("%q", s)
}

func (m *Model) viewQuit(cw int) []string {
	out := []string{kit.Title.Render(tr(m.lang, "quit.title")), ""}
	for i, a := range m.quitItems() {
		out = append(out, row(i == m.quitIdx, tr(m.lang, "act."+a), cw))
	}
	return out
}
