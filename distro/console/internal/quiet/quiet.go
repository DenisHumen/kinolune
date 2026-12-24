// SPDX-License-Identifier: MPL-2.0

// Package quiet keeps Bubble Tea from asking the terminal for its background
// colour. It asks in its own init, before main: a terminal without control
// sequences shows the question as rubbish and a serial port waits for the
// answer. The screens use the 16 basic colours on any background.
//
// Go initialises packages in the order of their paths as soon as what they
// import is ready, so this one, which needs only Lip Gloss, comes before
// Bubble Tea. tests/container-e2e.sh checks that nothing is asked.
package quiet

import "github.com/charmbracelet/lipgloss"

func init() { lipgloss.SetHasDarkBackground(true) }
