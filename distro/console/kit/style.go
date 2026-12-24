// SPDX-License-Identifier: MPL-2.0

package kit

import "github.com/charmbracelet/lipgloss"

// Styles use the 16 basic colours only (Linux console) and degrade to plain
// text on a serial console; the selection is always also marked with "> ".
var (
	Header = lipgloss.NewStyle().Reverse(true).Bold(true)
	Title  = lipgloss.NewStyle().Bold(true)
	Warn   = lipgloss.NewStyle().Bold(true).Foreground(lipgloss.Color("1"))
	OK     = lipgloss.NewStyle().Bold(true).Foreground(lipgloss.Color("2"))
	Sel    = lipgloss.NewStyle().Bold(true).Foreground(lipgloss.Color("6"))
	Muted  = lipgloss.NewStyle().Foreground(lipgloss.Color("8"))
	Keys   = lipgloss.NewStyle().Reverse(true)

	// The os-v3 look: three tiers (bold, normal, dim), inversion for the
	// focus, colour only on the status signs.
	Focus    = lipgloss.NewStyle().Reverse(true)
	Dim      = lipgloss.NewStyle().Faint(true)
	SignOK   = lipgloss.NewStyle().Foreground(lipgloss.Color("2"))
	SignWarn = lipgloss.NewStyle().Foreground(lipgloss.Color("3"))
	SignBad  = lipgloss.NewStyle().Foreground(lipgloss.Color("1"))
)
