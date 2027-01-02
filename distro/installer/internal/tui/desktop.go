// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"slices"
	"strings"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/installer/internal/answers"
)

// What the Desktop edition asks and says differently (DIST-042). Questions of
// the server (files on the system disk, the pool) are not there, and the screen
// scrDesk is one more.

// desktopSuffix marks the texts Desktop has instead of those of Server.
const desktopSuffix = "@desktop"

// trEdition is tr for texts an edition may have of its own.
func trEdition(lang int, edition, key string, args ...any) string {
	if edition == answers.EditionDesktop {
		if _, ok := texts[key+desktopSuffix]; ok {
			key += desktopSuffix
		}
	}
	return tr(lang, key, args...)
}

func (m *Model) text(key string, args ...any) string {
	return trEdition(m.lang, m.opt.Edition, key, args...)
}

func (m *Model) desktop() bool { return m.opt.Edition == answers.EditionDesktop }

// order are the question screens, as they come one after another.
func (m *Model) order() []screen {
	if !m.desktop() {
		return []screen{scrLang, scrDisk, scrLayout, scrHost, scrUser, scrNet, scrSummary}
	}
	out := []screen{scrLang, scrDisk, scrLayout, scrHost, scrUser, scrDesk, scrNet, scrSummary}
	if len(m.forms[scrLayout].Visible()) == 0 { // no TPM: encryption is all it asks
		out = slices.Delete(out, 2, 3)
	}
	return out
}

// beside is the screen n places after the one shown.
func (m *Model) beside(n int) screen {
	o := m.order()
	return o[slices.Index(o, m.scr)+n]
}

// choiceOf finds value among opts; one that is not there goes first.
func choiceOf(opts []string, value string) ([]string, int) {
	if i := slices.Index(opts, value); i >= 0 {
		return opts, i
	}
	return append([]string{value}, opts...), 0
}

// KeyboardText names the layouts of an XKB list: "English (US), Українська".
func KeyboardText(layouts string) string {
	names := strings.Split(layouts, ",")
	for i, l := range names {
		if t, ok := texts["kbd."+l]; ok {
			names[i] = t[0]
		}
	}
	return strings.Join(names, ", ")
}

// deskForm asks what opens at the start, the keyboard and the time zone. The
// suggestions follow the language until the person changes them.
func (m *Model) deskForm(b answers.Answers, old *kit.Form) *kit.Form {
	lang := Languages[m.lang].Code
	start, keyboard, zone := b.Start, b.Keyboard, b.Timezone
	if keyboard == "" {
		keyboard = answers.KeyboardOf(lang)
	}
	if zone == "" {
		zone = answers.TimezoneOf(lang)
	}
	if old != nil {
		start = m.startOf(old)
		if k := m.keyboards[old.Get("keyboard").Sel]; k != m.suggested[0] {
			keyboard = k
		}
		if z := m.zones[old.Get("zone").Sel]; z != m.suggested[1] {
			zone = z
		}
	}
	m.suggested = [2]string{b.Keyboard, b.Timezone}
	if b.Keyboard == "" {
		m.suggested[0] = answers.KeyboardOf(lang)
	}
	if b.Timezone == "" {
		m.suggested[1] = answers.TimezoneOf(lang)
	}
	f := &kit.Form{Fields: []*kit.Field{
		{ID: "start", Label: "desk.start", Kind: kit.Choice, Opts: []string{tr(m.lang, "desk.tv"), tr(m.lang, "desk.desktop")}},
		{ID: "keyboard", Label: "desk.keyboard", Kind: kit.Choice},
		{ID: "zone", Label: "desk.zone", Kind: kit.Choice},
	}}
	if start == answers.StartDesktop {
		f.Get("start").Sel = 1
	}
	m.keyboards, f.Get("keyboard").Sel = choiceOf(answers.Keyboards, keyboard)
	for _, k := range m.keyboards {
		f.Get("keyboard").Opts = append(f.Get("keyboard").Opts, KeyboardText(k))
	}
	m.zones, f.Get("zone").Sel = choiceOf(answers.Timezones, zone)
	f.Get("zone").Opts = m.zones
	return f
}

func (m *Model) startOf(f *kit.Form) string {
	return []string{answers.StartTV, answers.StartDesktop}[f.Get("start").Sel]
}

// deskAnswers takes the screen into the answer file.
func (m *Model) deskAnswers(a *answers.Answers) {
	f := m.forms[scrDesk]
	a.Start, a.Keyboard, a.Timezone = m.startOf(f), m.keyboards[f.Get("keyboard").Sel], m.zones[f.Get("zone").Sel]
}

// startText says what opens when the computer starts.
func (m *Model) startText(a *answers.Answers) string {
	if a.Start == answers.StartDesktop {
		return tr(m.lang, "desk.desktop")
	}
	return tr(m.lang, "desk.tv")
}
