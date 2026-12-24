// SPDX-License-Identifier: MPL-2.0

package kit

import (
	"bytes"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"
)

// Bar draws [#####-----]; an unknown amount (f < 0) is a block that runs
// back and forth with the time now (ms).
func Bar(f float64, w int, now int64) string {
	in := w - 2
	if f < 0 {
		const blk = 4
		span := in - blk
		pos := int(now/250) % (2 * span)
		if pos > span {
			pos = 2*span - pos
		}
		return "[" + strings.Repeat("-", pos) + strings.Repeat("#", blk) + strings.Repeat("-", span-pos) + "]"
	}
	n := int(f*float64(in) + 0.5)
	return "[" + strings.Repeat("#", n) + strings.Repeat("-", in-n) + "]"
}

// Gauge is a solid bar of w cells for a share of 0…1.
func Gauge(f float64, w int) string {
	n := int(min(max(f, 0), 1)*float64(w) + 0.5)
	return strings.Repeat("█", n) + strings.Repeat("░", w-n)
}

// RepaintMsg asks for a full repaint.
type RepaintMsg struct{}

// Repaints lists full repaints after the start (BUG-033): the Linux console
// may get its Cyrillic font only after the first screen is drawn, and cells
// already drawn keep the glyphs of the old font.
func Repaints(after []time.Duration) tea.Cmd {
	cmds := make([]tea.Cmd, 0, len(after))
	for _, d := range after {
		cmds = append(cmds, tea.Tick(d, func(time.Time) tea.Msg { return RepaintMsg{} }))
	}
	return tea.Batch(cmds...)
}

// LineWriter cuts a stream (output of commands, \r progress included) into
// clean lines and hands each to Line.
type LineWriter struct {
	Line func(string)
	buf  []byte
}

// Write implements io.Writer.
func (w *LineWriter) Write(p []byte) (int, error) {
	w.buf = append(w.buf, p...)
	for {
		i := bytes.IndexAny(w.buf, "\r\n")
		if i < 0 {
			break
		}
		w.send(string(w.buf[:i]))
		w.buf = w.buf[i+1:]
	}
	return len(p), nil
}

// Flush hands over the last line without its end.
func (w *LineWriter) Flush() {
	if len(w.buf) > 0 {
		w.send(string(w.buf))
		w.buf = nil
	}
}

func (w *LineWriter) send(s string) {
	if s = strings.TrimRight(StripANSI(s), " \t"); s != "" {
		w.Line(s)
	}
}
