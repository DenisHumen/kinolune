// SPDX-License-Identifier: MPL-2.0

package kit

import (
	"slices"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

func TestClean(t *testing.T) {
	for in, want := range map[string]string{
		"plain":                        "plain",
		"a\x1b[2Jb\x1b[31mc":           "abc",
		"\x1b]0;title\x07x":            "x",
		"\x1b]0;title\x1b\\x":          "0;title\\x",
		"lone \x1b esc \u009b31m":      "lone  esc 31m",
		"tab\tnl\nbell\a":              "tab nl bell",
		"bad \xff\xfe bytes":           "bad  bytes",
		"\u202eevil\u202c \u200bspace": "evil space",
		"Кириллица — «да»":             "Кириллица — «да»",
	} {
		got := Clean(in)
		if strings.ContainsAny(got, "\x1b\u009b\a\n\r\t\u202e") {
			t.Errorf("%q still has controls: %q", in, got)
		}
		if in != "\x1b]0;title\x1b\\x" && got != want {
			t.Errorf("%q: %q, want %q", in, got, want)
		}
	}
}

func TestTextFits(t *testing.T) {
	if got := Fit("left", "right", 12); got != "left   right" {
		t.Errorf("%q", got)
	}
	if got := Fit("a long left side", "right", 8); lipgloss.Width(got) != 8 {
		t.Errorf("%q", got)
	}
	for _, l := range Wrap("Каждый файл на двух дисках: половина места", 12) {
		if lipgloss.Width(l) > 12 {
			t.Errorf("%q", l)
		}
	}
	if got := Hang("1. one two three four", 10); !slices.Equal(got, []string{"1. one two", "   three", "   four"}) {
		t.Errorf("%q", got)
	}
}

func TestWrapLongWord(t *testing.T) {
	path := strings.Repeat("папка/", 20)
	got := Wrap("open "+path+" failed", 12)
	for _, l := range got {
		if lipgloss.Width(l) > 12 || l == "" {
			t.Errorf("%q", l)
		}
	}
	if s := strings.Join(got, ""); !strings.Contains(s, path) || !strings.HasSuffix(s, "failed") {
		t.Errorf("%q", got)
	}
	if got := Wrap("a\n\nb", 3); !slices.Equal(got, []string{"a", "", "b"}) {
		t.Errorf("%q", got)
	}
}

func TestASCII(t *testing.T) {
	if got := ASCII("nas\u045b2J, Архив 世 a\u00a0b \x7f"); got != "nas?2J, ????? ? a b ?" {
		t.Errorf("%q", got)
	}
	if got := Signs("● Архив"); got != "[ok] Архив" {
		t.Errorf("%q", got)
	}
	got := ASCII("● ok │ ▲   media … ──")
	for _, r := range got {
		if r > 127 {
			t.Fatalf("%q", got)
		}
	}
	// The sign takes the cells left for it: the columns do not move.
	if a, b := "▲   media", ASCII("▲   media"); lipgloss.Width(a) != lipgloss.Width(b)+0 {
		t.Errorf("%q → %q", a, b)
	}
}

func TestGauge(t *testing.T) {
	for f, n := range map[float64]int{-1: 0, 0: 0, 0.5: 5, 1: 10, 7: 10} {
		g := Gauge(f, 10)
		if strings.Count(g, "█") != n || lipgloss.Width(g) != 10 {
			t.Errorf("%v: %q", f, g)
		}
	}
}

func TestForm(t *testing.T) {
	on := &Field{ID: "on", Kind: Toggle}
	f := &Form{Fields: []*Field{on,
		{ID: "a", Kind: Text, In: NewInput("", false), Show: func() bool { return on.On }},
		{ID: "c", Kind: Choice, Opts: []string{"x", "y"}}}}
	if len(f.Visible()) != 2 {
		t.Fatal("a hidden field is visible")
	}
	on.Update(tea.KeyMsg{Type: tea.KeySpace, Runes: []rune{' '}})
	if len(f.Visible()) != 3 {
		t.Fatal("the toggle does not show the field")
	}
	f.Focus = 1
	f.FocusInput()
	f.Visible()[1].Update(tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(" hi ")})
	if f.Value("a") != "hi" {
		t.Errorf("%q", f.Value("a"))
	}
	c := f.Get("c")
	c.Update(tea.KeyMsg{Type: tea.KeyLeft})
	if c.Sel != 1 {
		t.Error("a choice does not wrap around")
	}
}

func TestLineWriter(t *testing.T) {
	var got []string
	w := &LineWriter{Line: func(s string) { got = append(got, s) }}
	_, _ = w.Write([]byte("one\ntw"))
	_, _ = w.Write([]byte("o\r\x1b[1mthree\x1b[0m  \n\nlast"))
	w.Flush()
	if !slices.Equal(got, []string{"one", "two", "three", "last"}) {
		t.Errorf("%q", got)
	}
}
