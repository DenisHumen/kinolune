// SPDX-License-Identifier: MPL-2.0

// Package kit is what the terminal programs of Kinolune OS share: the
// installer (distro/installer) and the server management (kinolune-console).
// Text that fits the cells it is given, the 16-colour styles, form fields,
// progress bars and full repaints. No texts of its own: those belong to the
// programs.
package kit

import (
	"regexp"
	"strings"
	"unicode"

	"github.com/charmbracelet/lipgloss"
)

// Width is the number of cells s takes.
func Width(s string) int { return lipgloss.Width(s) }

// Fit puts left and right on one line of width w, padded with spaces.
func Fit(left, right string, w int) string {
	gap := w - lipgloss.Width(left) - lipgloss.Width(right)
	if gap < 1 {
		return Truncate(left, w)
	}
	return left + strings.Repeat(" ", gap) + right
}

// Truncate cuts s to w columns.
func Truncate(s string, w int) string {
	if lipgloss.Width(s) <= w {
		return s
	}
	return lipgloss.NewStyle().MaxWidth(w).Render(s)
}

// Wrap breaks s into lines of at most w columns at spaces; a word wider than
// a line (a path, an address) is split, never lost.
func Wrap(s string, w int) []string {
	var out []string
	for _, para := range strings.Split(s, "\n") {
		line := ""
		for _, word := range strings.Fields(para) {
			for w > 0 && lipgloss.Width(word) > w {
				if line != "" {
					out = append(out, line)
					line = ""
				}
				n := prefix(word, w)
				out = append(out, word[:n])
				word = word[n:]
			}
			switch {
			case line == "":
				line = word
			case lipgloss.Width(line)+1+lipgloss.Width(word) <= w:
				line += " " + word
			default:
				out = append(out, line)
				line = word
			}
		}
		out = append(out, line)
	}
	return out
}

// prefix is how many bytes of s fit into w columns, at least one character.
func prefix(s string, w int) int {
	used := 0
	for i, r := range s {
		used += lipgloss.Width(string(r))
		if used > w && i > 0 {
			return i
		}
	}
	return len(s)
}

// Hang wraps a numbered step with its continuation lines under the text.
func Hang(s string, w int) []string {
	first := Wrap(s, w)
	if len(first) == 1 {
		return first
	}
	out := first[:1]
	rest := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(s), first[0]))
	for _, l := range Wrap(rest, w-3) {
		out = append(out, "   "+l)
	}
	return out
}

// Pad fills s with spaces to w columns.
func Pad(s string, w int) string {
	return s + strings.Repeat(" ", max(0, w-lipgloss.Width(s)))
}

var ansiRe = regexp.MustCompile(`\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07|\x1b[@-Z\\-_]`)

// StripANSI removes escape sequences.
func StripANSI(s string) string { return ansiRe.ReplaceAllString(s, "") }

// Clean makes a string from outside (a log line, a disk or network name) safe
// to draw: no escape sequences, no control or direction-changing characters.
// A tab or a line break becomes one space.
func Clean(s string) string {
	s = StripANSI(s)
	return strings.Map(func(r rune) rune {
		switch {
		case r == '\t' || r == '\n' || r == '\r':
			return ' '
		// Cc: C0 and C1 controls (a lone ESC or CSI), Cf: bidi overrides and
		// zero-width characters, U+FFFD: bytes that are not UTF-8.
		case unicode.Is(unicode.Cc, r), unicode.Is(unicode.Cf, r), r == unicode.ReplacementChar:
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, ""))
}

// Marker is the sign of the selected row; it does not depend on colour.
func Marker(sel bool) string {
	if sel {
		return "> "
	}
	return "  "
}

// asciiGlyphs replaces what a terminal without UTF-8 cannot show. The status
// signs grow to the four cells the screens leave for them.
var asciiGlyphs = strings.NewReplacer(
	"●   ", "[ok]", "▲   ", "[!!]", "■   ", "[XX]", "○   ", "[--]",
	"●", "[ok]", "▲", "[!!]", "■", "[XX]", "○", "[--]",
	"─", "-", "│", "|", "█", "#", "░", ".", "·", "-", "…", "...",
	"—", "-", "–", "-", "«", "\"", "»", "\"", "“", "\"", "”", "\"", "’", "'", "°", "", "№", "No",
	"↑↓", "Up/Down", "←→", "Left/Right", "↑", "Up", "↓", "Down", "←", "Left", "→", "Right", "×", "x",
)

var consoleGlyphs = strings.NewReplacer("●", "•", "○", "-")

// Console replaces the signs that Terminus, the font of the server's own
// screen, does not have.
func Console(s string) string { return consoleGlyphs.Replace(s) }

// Signs replaces frames and signs with plain characters; letters stay.
func Signs(s string) string { return asciiGlyphs.Replace(s) }

// ASCII is s for a terminal without UTF-8: signs become plain characters and
// every other character a question mark. The bytes of a letter must not get
// through: such a terminal takes some of them (0x9B, 0x9D) for control
// sequences, and names and log lines come from outside.
func ASCII(s string) string {
	return strings.Map(func(r rune) rune {
		switch {
		case r < 0x7f:
			return r
		case unicode.IsSpace(r):
			return ' '
		}
		return '?'
	}, Signs(s))
}
