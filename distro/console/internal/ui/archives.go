// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"slices"

	tea "github.com/charmbracelet/bubbletea"

	"github.com/DenisHumen/kinolune/distro/console/internal/client"
	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// Media archives (DIST-023): made in the same wizard as pools, shown in the
// same list. Their disks are changed in the web admin.

const archiveParity = "parity"

func archiveLevel(a client.Archive) level {
	switch a.State {
	case "ok", "protecting", "checking":
		return ok
	case "held", "failed", "rebuilding":
		return warn
	case "degraded", "down":
		return bad
	}
	return unknown
}

func (m *Model) archiveWord(a client.Archive) string {
	word := m.t("pool.health_unknown")
	switch a.State {
	case "ok", "protecting", "held":
		word = m.t("archive.state_" + a.State)
	case "failed":
		word = m.t("archive.state_failed")
		if a.Last.Restore != "" {
			word = m.t("archive.state_restore_waits")
		}
	case "degraded", "rebuilding", "checking":
		word = m.t("pool.health_" + a.State)
	case "down":
		word = m.t("pool.not_mounted")
	}
	if a.Job != "" && a.Progress >= 0 {
		word += ", " + percent(a.Progress, 1)
	}
	return word
}

func (m *Model) findArchive(name string) (client.Archive, bool) {
	if st := data[client.Storage](m, "storage"); st != nil {
		if i := slices.IndexFunc(st.Archives, func(a client.Archive) bool { return a.Name == name }); i >= 0 {
			return st.Archives[i], true
		}
	}
	return client.Archive{}, false
}

func (m *Model) archiveRows(st *client.Storage) []row {
	var rows []row
	for _, a := range st.Archives {
		lv := archiveLevel(a)
		size := m.t("tui.pool_not_mounted")
		if a.Size > 0 {
			size = m.bytes(a.Size) + ", " + m.t("pool.used_meta", "p", percent(float64(a.Size-min(a.Free, a.Size)), float64(a.Size)))
		}
		rows = append(rows, button("archive:"+a.Name, m.cols(12, lv.sign()+" "+a.Label(), 18, m.word(lv), size), "tui.k.open",
			func() tea.Cmd { return m.push(m.archivePage(a.Name)) }))
		if lv != ok {
			rows = append(rows, row{text: "    " + m.archiveWord(a), dim: true})
		}
	}
	return rows
}

// archiveNotes say what is wrong and what to do.
func (m *Model) archiveNotes(a client.Archive) []row {
	var rows []row
	add := func(key string, args ...any) { rows = append(rows, m.indented(m.t(key, args...))...) }
	var lost []client.ArchiveDisk
	for _, d := range a.Disks {
		if d.State == "missing" {
			lost = append(lost, d)
		}
	}
	switch {
	case len(lost) > 1:
		add("archive.lost_many", "n", len(lost))
	case len(lost) == 1 && lost[0].Slot == archiveParity:
		add("archive.lost_parity")
	case len(lost) == 1:
		add("archive.lost_one")
	case a.State == "down":
		add("archive.down")
	case a.Last.Restore != "" && a.Job != "":
		add("archive.restoring")
	case a.Last.Restore != "":
		add("archive.restore_waits")
	}
	if a.Last.Held > 0 && a.Last.Restore == "" {
		add("archive.held", "n", a.Last.Held)
	}
	if a.Last.Error != "" {
		add("archive.failed", "error", a.Last.Error)
	}
	if a.Last.Lost > 0 {
		add("archive.lost_files", "n", a.Last.Lost)
	}
	switch {
	case a.Last.Broken > 0:
		add("archive.broken", "n", a.Last.Broken)
	case a.Last.Errors > 0:
		add("archive.repaired", "n", a.Last.Errors)
	}
	return rows
}

func (m *Model) archivePage(name string) *page {
	p := &page{needs: []string{"storage", "disks"}}
	p.title = func() string {
		label := name
		if a, found := m.findArchive(name); found {
			label = a.Label()
		}
		return m.t("tree.storage") + " / " + label
	}
	p.rows = func() []row {
		if w := m.waiting("storage"); w != nil {
			return w
		}
		a, found := m.findArchive(name)
		if !found {
			return m.para(m.t("archive.not_found", "name", name))
		}
		rows := append([]row{m.state(archiveLevel(a), m.archiveWord(a))}, m.archiveNotes(a)...)
		if a.Job != "" && a.Progress >= 0 {
			rows = append(rows, row{text: "  " + kit.Bar(a.Progress, 24, 0)})
		}
		rows = append(rows, row{})
		used, free := "", ""
		if a.Size > 0 {
			u := a.Size - min(a.Free, a.Size)
			used, free = m.usedOf(u, a.Size)+" ("+percent(float64(u), float64(a.Size))+")", m.bytes(a.Free)
		}
		sync := m.t("archive.never")
		if !a.Last.LastSync.IsZero() {
			sync = m.when(a.Last.LastSync)
		}
		rows = append(rows, m.facts(m.t("pool.layout"), m.t("archive.title_one"), m.t("pool.used"), used, m.t("pool.free"), free, m.t("archive.last_sync"), sync)...)
		rows = append(rows, row{}, row{text: m.t("tui.pool_disks"), bold: true})
		for _, d := range a.Disks {
			lv, word := unknown, m.t("level.unknown")
			switch d.State {
			case "ok":
				lv, word = ok, m.t("pool.member_ok")
			case "missing":
				lv, word = bad, m.t("pool.member_state_missing")
			case "rebuilding":
				lv, word = warn, m.t("pool.member_state_rebuilding")
			}
			role := m.t("archive.slot_files")
			if d.Slot == archiveParity {
				role = m.t("archive.slot_parity")
			}
			dev := m.t("pool.unknown_disk")
			if d.Device != "" {
				dev = shortDev(d.Device)
			}
			rows = append(rows, row{text: "  " + m.cols(13, lv.sign()+" "+dev, 18, role, 18, word, m.bytes(d.Size))})
		}
		return append(append(rows, row{}), m.para(m.t("tui.archive_web"))...)
	}
	return p
}
