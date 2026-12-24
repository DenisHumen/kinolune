// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
)

// LocalSessionVeto is for a machine whose viewer sits in front of it (Kinolune
// OS Desktop, DIST-042): there is no media server to ask. An automatic reboot
// waits while a sound card plays (a film, music, a call) or the desktop is
// open, where work may be unsaved. An idle TV mode does not hold it.
type LocalSessionVeto struct {
	// Proc is /proc; tests use a folder.
	Proc string
}

// Busy implements Vetoer.
func (v LocalSessionVeto) Busy(context.Context) (bool, string, error) {
	// PipeWire closes the card a few seconds after the last sound.
	streams, err := filepath.Glob(filepath.Join(v.Proc, "asound", "card*", "pcm*p", "sub*", "status"))
	if err != nil {
		return false, "", err
	}
	for _, f := range streams {
		if data, err := os.ReadFile(f); err == nil && bytes.Contains(data, []byte("state: RUNNING")) {
			return true, "sound is playing", nil
		}
	}
	names, err := filepath.Glob(filepath.Join(v.Proc, "[0-9]*", "comm"))
	if err != nil {
		return false, "", err
	}
	for _, f := range names {
		// A process may be gone by now: not an error.
		if data, err := os.ReadFile(f); err == nil && string(bytes.TrimSpace(data)) == "plasmashell" {
			return true, "the desktop is open", nil
		}
	}
	return false, "", nil
}
