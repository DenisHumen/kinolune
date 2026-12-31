// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	"rsc.io/qr"

	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// The recovery key of an encrypted disk (DIST-022): shown once, after the
// installation, as text and as a QR code. The person types its end back, so
// nobody goes past it without looking.

// KeySink is the optional side of the log writer that Env.Install tells the
// recovery key to. The key never goes into the log.
type KeySink interface {
	RecoveryKey(string)
}

type keyMsg string

// RecoveryKey implements KeySink.
func (w *lineWriter) RecoveryKey(k string) { w.ch <- keyMsg(k) }

// KeyTail is the part of the key the person types back: its last group.
func KeyTail(key string) string { return key[strings.LastIndex(key, "-")+1:] }

func (m *Model) keyKey(k tea.KeyMsg) (tea.Model, tea.Cmd) {
	if k.String() == "enter" {
		if !strings.EqualFold(strings.TrimSpace(m.confirm.Value()), KeyTail(m.recovery)) {
			m.msg = tr(m.lang, "key.wrong")
			return m, nil
		}
		m.scr = scrDone
		return m, nil
	}
	var cmd tea.Cmd
	m.confirm, cmd = m.confirm.Update(k)
	return m, cmd
}

func (m *Model) viewKey(cw int) []string {
	code := QRLines(m.recovery)
	w := cw
	if side := lipgloss.Width(strings.Join(code, "\n")) + 2; len(code) <= m.h-4 && cw-side >= 36 {
		w = cw - side
	} else {
		code = nil
	}
	out := []string{kit.Title.Render(tr(m.lang, "key.title"))}
	out = append(out, kit.Wrap(tr(m.lang, "key.why"), w)...)
	out = append(out, "")
	g := strings.SplitAfter(m.recovery, "-")
	for i := 0; i+1 < len(g); i += 2 {
		out = append(out, "  "+kit.Sel.Render(g[i]+g[i+1]))
	}
	out = append(out, "")
	out = append(out, kit.Wrap(tr(m.lang, "key.ask"), w)...)
	out = append(out, kit.Sel.Render("> ["+kit.Pad(m.confirm.View(), min(m.confirm.Width, w-5))+"]"))
	for i, l := range code {
		for len(out) <= i {
			out = append(out, "")
		}
		out[i] = kit.Pad(out[i], w+2) + qrStyle.Render(l)
	}
	return out
}

// Light modules are drawn, dark ones are the background of the screen.
var qrStyle = lipgloss.NewStyle().Foreground(lipgloss.Color("15")).Background(lipgloss.Color("0"))

// QRLines draws text as a QR code, two modules to a character, with a light
// border of two modules.
func QRLines(text string) []string {
	c, err := qr.Encode(text, qr.L)
	if err != nil {
		return nil
	}
	const border = 2
	light := func(x, y int) bool {
		in := x >= -border && y >= -border && x < c.Size+border && y < c.Size+border
		return in && !c.Black(x, y) // outside the code Black is false
	}
	var out []string
	for y := -border; y < c.Size+border; y += 2 {
		var b strings.Builder
		for x := -border; x < c.Size+border; x++ {
			switch up, down := light(x, y), light(x, y+1); {
			case up && down:
				b.WriteRune('█')
			case up:
				b.WriteRune('▀')
			case down:
				b.WriteRune('▄')
			default:
				b.WriteRune(' ')
			}
		}
		out = append(out, b.String())
	}
	return out
}
