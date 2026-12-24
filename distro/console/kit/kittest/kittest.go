// SPDX-License-Identifier: MPL-2.0

// Package kittest is the golden-screen harness of the terminal programs:
// named keys and screens compared with files (go test -update rewrites them).
package kittest

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
	_ "github.com/charmbracelet/x/exp/golden" // defines the -update flag
)

// Updating tells whether -update asks to rewrite the golden screens.
func Updating() bool {
	f := flag.Lookup("update")
	return f != nil && f.Value.String() == "true"
}

var keyNames = map[string]tea.KeyType{
	"enter": tea.KeyEnter, "esc": tea.KeyEsc, "up": tea.KeyUp, "down": tea.KeyDown, "left": tea.KeyLeft,
	"right": tea.KeyRight, "tab": tea.KeyTab, "shift+tab": tea.KeyShiftTab, "space": tea.KeySpace,
	"ctrl+c": tea.KeyCtrlC, "backspace": tea.KeyBackspace, "ctrl+u": tea.KeyCtrlU,
	"home": tea.KeyHome, "end": tea.KeyEnd, "pgup": tea.KeyPgUp, "pgdown": tea.KeyPgDown,
	"f1": tea.KeyF1, "f2": tea.KeyF2, "f3": tea.KeyF3, "f5": tea.KeyF5, "f9": tea.KeyF9,
}

// Key is a named key; "=text" is typed text.
func Key(t testing.TB, k string) tea.KeyMsg {
	t.Helper()
	if strings.HasPrefix(k, "=") {
		return tea.KeyMsg{Type: tea.KeyRunes, Runes: []rune(k[1:])}
	}
	typ, ok := keyNames[k]
	if !ok {
		t.Fatalf("unknown key %q", k)
	}
	msg := tea.KeyMsg{Type: typ}
	if typ == tea.KeySpace {
		msg.Runes = []rune{' '}
	}
	return msg
}

// Screen is what a golden screen must satisfy.
type Screen struct {
	W, H int
	// Forbidden are characters the screen must not have (the console font
	// lacks them).
	Forbidden string
}

// Golden checks the size of view and compares it with file. Trailing spaces
// are noise in the golden files.
func Golden(t testing.TB, file, view string, s Screen) {
	t.Helper()
	lines := strings.Split(view, "\n")
	if len(lines) != s.H {
		t.Errorf("%s: %d lines, want %d", file, len(lines), s.H)
	}
	for i, l := range lines {
		if w := lipgloss.Width(l); w > s.W {
			t.Errorf("%s: line %d is %d columns wide: %q", file, i+1, w, l)
		}
		if s.Forbidden != "" && strings.ContainsAny(l, s.Forbidden) {
			t.Errorf("%s: line %d has a glyph the console font may lack: %q", file, i+1, l)
		}
		lines[i] = strings.TrimRight(l, " ")
	}
	Compare(t, file, strings.Join(lines, "\n")+"\n")
}

// Compare compares got with file, or writes it with -update.
func Compare(t testing.TB, file, got string) {
	t.Helper()
	if Updating() {
		if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(file, []byte(got), 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	want, err := os.ReadFile(file)
	if err != nil {
		t.Fatalf("%v (run go test -update)", err)
	}
	if got != string(want) {
		t.Errorf("the screen differs from %s (go test -update to accept):\n%s", file, got)
	}
}
