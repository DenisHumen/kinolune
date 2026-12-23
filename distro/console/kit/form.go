// SPDX-License-Identifier: MPL-2.0

package kit

import (
	"strings"

	"github.com/charmbracelet/bubbles/cursor"
	"github.com/charmbracelet/bubbles/textinput"
	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"
)

// Move is the new index in a list of n rows after a navigation key.
func Move(idx, n int, k string) int {
	switch k {
	case "up", "shift+tab":
		if idx > 0 {
			idx--
		}
	case "down", "tab":
		if idx < n-1 {
			idx++
		}
	case "home":
		idx = 0
	case "end":
		idx = n - 1
	}
	return idx
}

// NewInput is a one-line text input; a secret one shows asterisks.
func NewInput(value string, secret bool) textinput.Model {
	in := textinput.New()
	in.Prompt = ""
	in.CharLimit = 253
	in.Width = 40
	in.Cursor.SetMode(cursor.CursorStatic)
	if secret {
		in.EchoMode = textinput.EchoPassword
		in.EchoCharacter = '*'
		in.CharLimit = 128
	}
	in.SetValue(value)
	return in
}

// FieldKind is what a field holds.
type FieldKind int

// Kinds of fields.
const (
	Text FieldKind = iota
	Toggle
	Choice
)

// Field is one row of a form.
type Field struct {
	ID    string
	Label string // text key of the program
	Kind  FieldKind
	In    textinput.Model
	On    bool
	Opts  []string
	Sel   int
	// Show hides the field while it returns false (nil: always shown).
	Show func() bool
}

// Row draws the field; labelW is the width of the label column.
func (f *Field) Row(sel bool, label string, labelW int) string {
	switch f.Kind {
	case Toggle:
		box := "[ ] "
		if f.On {
			box = "[x] "
		}
		return Marker(sel) + box + label
	case Choice:
		return Marker(sel) + Pad(label, labelW) + "  < " + f.Opts[f.Sel] + " >"
	}
	return Marker(sel) + Pad(label, labelW) + "  [" + Pad(f.In.View(), f.In.Width) + "]"
}

// Update handles a key that is not navigation.
func (f *Field) Update(k tea.KeyMsg) tea.Cmd {
	switch f.Kind {
	case Toggle:
		if s := k.String(); s == " " || s == "left" || s == "right" {
			f.On = !f.On
		}
	case Choice:
		switch k.String() {
		case "left":
			f.Sel = (f.Sel + len(f.Opts) - 1) % len(f.Opts)
		case "right", " ":
			f.Sel = (f.Sel + 1) % len(f.Opts)
		}
	default:
		var cmd tea.Cmd
		f.In, cmd = f.In.Update(k)
		return cmd
	}
	return nil
}

// Form is a list of fields with a focus among the visible ones.
type Form struct {
	Fields []*Field
	Focus  int
}

// Get returns the field with an id; a wrong id is a mistake in the program.
func (f *Form) Get(id string) *Field {
	for _, x := range f.Fields {
		if x.ID == id {
			return x
		}
	}
	panic("no field " + id)
}

// Value is the text of a field without outer spaces.
func (f *Form) Value(id string) string { return strings.TrimSpace(f.Get(id).In.Value()) }

// Visible are the fields shown now.
func (f *Form) Visible() []*Field {
	var out []*Field
	for _, x := range f.Fields {
		if x.Show == nil || x.Show() {
			out = append(out, x)
		}
	}
	return out
}

// FocusInput gives the text cursor to the focused field only.
func (f *Form) FocusInput() {
	vis := f.Visible()
	if f.Focus >= len(vis) {
		f.Focus = len(vis) - 1
	}
	for i, x := range vis {
		if i == f.Focus && x.Kind == Text {
			x.In.Focus()
		} else {
			x.In.Blur()
		}
	}
}

// LabelWidth is the width of the label column: toggles do not take part.
func (f *Form) LabelWidth(text func(string) string) int {
	w := 0
	for _, x := range f.Visible() {
		if x.Kind != Toggle {
			w = max(w, lipgloss.Width(text(x.Label)))
		}
	}
	return w
}
