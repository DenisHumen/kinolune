// SPDX-License-Identifier: MPL-2.0

package ui

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/DenisHumen/kinolune/distro/console/kit"
)

// level is how something is doing. The sign carries it without colour, and
// the word always stands beside it.
type level int

const (
	off level = iota
	ok
	unknown
	warn
	bad
)

func (l level) sign() string {
	switch l {
	case ok:
		return "●"
	case warn:
		return "▲"
	case bad:
		return "■"
	}
	return "○"
}

// word is the common word of a level.
func (m *Model) word(l level) string {
	switch l {
	case ok:
		return m.t("tui.st.ok")
	case warn:
		return m.t("tui.st.warn")
	case bad:
		return m.t("tui.st.bad")
	case off:
		return m.t("svc.inactive")
	}
	return m.t("tui.st.unknown")
}

// state is «▲ Требует внимания», a line of its own at the top of an object.
func (m *Model) state(l level, word string) row { return row{text: l.sign() + " " + word, bold: true} }

// num is a number with the decimal mark and the thousands of the language.
func (m *Model) num(f float64, digits int) string {
	s := strconv.FormatFloat(f, 'f', digits, 64)
	whole, frac, _ := strings.Cut(s, ".")
	sep, dot := " ", ","
	if m.d.Lang == "en" {
		sep, dot = ",", "."
	}
	var b strings.Builder
	for i, r := range whole {
		if i > 0 && (len(whole)-i)%3 == 0 && whole[i-1] != '-' {
			b.WriteString(sep)
		}
		b.WriteRune(r)
	}
	if frac != "" {
		b.WriteString(dot + frac)
	}
	return b.String()
}

// scaled is a size in its unit: 4,0 and ТБ.
func (m *Model) scaled(n uint64) (string, string) {
	f, i := float64(n), 0
	units := []string{"unit.b", "unit.kb", "unit.mb", "unit.gb", "unit.tb"}
	for f >= 1000 && i < len(units)-1 {
		f /= 1000
		i++
	}
	digits := 0
	if i > 0 && f < 9.95 {
		digits = 1
	}
	return m.num(f, digits), m.t(units[i])
}

func (m *Model) bytes(n uint64) string {
	v, u := m.scaled(n)
	return v + " " + u
}

// usedOf is «2,8 из 4,0 ТБ»: the unit once when both have it.
func (m *Model) usedOf(used, total uint64) string {
	v, u := m.scaled(used)
	tv, tu := m.scaled(total)
	if u == tu {
		return m.t("node.mem_of", "used", v, "total", tv+" "+tu)
	}
	return m.t("node.mem_of", "used", v+" "+u, "total", tv+" "+tu)
}

func percent(part, whole float64) string {
	if whole <= 0 {
		return "—"
	}
	return strconv.Itoa(int(math.Round(min(max(part/whole, 0), 1)*100))) + " %"
}

// duration is «3 д 4 ч».
func (m *Model) duration(d time.Duration) string {
	s := int(d.Seconds())
	switch {
	case s >= 86400:
		return m.t("dur.dh", "d", s/86400, "h", s%86400/3600)
	case s >= 3600:
		return m.t("dur.hm", "h", s/3600, "m", s%3600/60)
	}
	return m.t("dur.m", "m", s/60)
}

// elapsed is the time since at with seconds.
func (m *Model) elapsed(at time.Time) string {
	s := max(0, int(m.o.Now().Sub(at).Seconds()))
	if s >= 3600 {
		return m.duration(time.Duration(s) * time.Second)
	}
	return fmt.Sprintf("%d:%02d", s/60, s%60)
}

// day is «Сегодня» or «19 дек».
func (m *Model) day(at time.Time) string {
	at, now := at.Local(), m.o.Now().Local()
	if at.YearDay() == now.YearDay() && at.Year() == now.Year() {
		return m.t("tui.today")
	}
	months := strings.Fields(m.t("tui.months"))
	mon := at.Format("01")
	if len(months) == 12 {
		mon = months[at.Month()-1]
	}
	s := m.t("tui.date", "d", at.Day(), "m", mon)
	if at.Year() != now.Year() {
		s += " " + strconv.Itoa(at.Year())
	}
	return s
}

// since is a time after «с»: «07:05» of today, «25 ноя, 07:59» of another day.
func (m *Model) since(at time.Time) string {
	if d := m.day(at); d != m.t("tui.today") {
		return d + ", " + at.Local().Format("15:04")
	}
	return at.Local().Format("15:04")
}

// lower is s with a small first letter, for a phrase it does not start.
func lower(s string) string {
	r, n := utf8.DecodeRuneInString(s)
	return string(unicode.ToLower(r)) + s[n:]
}

// when is «сегодня, 07:05».
func (m *Model) when(at time.Time) string {
	if at.IsZero() {
		return "—"
	}
	return m.day(at) + ", " + at.Local().Format("15:04")
}

// spin is the sign of work without a known share.
func (m *Model) spin() string {
	return string(`|/-\`[m.o.Now().Unix()%4])
}

// cols puts cells into columns; a cell too long loses its end.
func (m *Model) cols(cells ...any) string {
	var b strings.Builder
	for i := 0; i+1 < len(cells); i += 2 {
		w := cells[i].(int)
		b.WriteString(kit.Pad(m.cut(cells[i+1].(string), w-1), w))
	}
	if len(cells)%2 == 1 {
		b.WriteString(cells[len(cells)-1].(string))
	}
	return strings.TrimRight(b.String(), " ")
}

// cut shortens s to w cells with an ellipsis.
func (m *Model) cut(s string, w int) string {
	s = m.a(s)
	if kit.Width(s) <= w {
		return s
	}
	dots := m.a("…")
	return kit.Truncate(s, max(0, w-kit.Width(dots))) + dots
}

// facts are «name  value» lines with one column of names.
func (m *Model) facts(pairs ...string) []row {
	w := 0
	for i := 0; i < len(pairs); i += 2 {
		if pairs[i+1] != "" {
			w = max(w, kit.Width(m.a(pairs[i])))
		}
	}
	w = min(w, 26)
	var out []row
	for i := 0; i < len(pairs); i += 2 {
		if pairs[i+1] == "" {
			continue
		}
		out = append(out, row{text: kit.Pad(m.cut(pairs[i], w), w) + "  " + m.cut(pairs[i+1], bodyW-w-2)})
	}
	return out
}

func yesNo(m *Model, b bool) string {
	if b {
		return m.t("svc.yes")
	}
	return m.t("svc.no")
}
