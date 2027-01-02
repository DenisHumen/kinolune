// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os/exec"
	"strings"
)

// PoolVeto stops an automatic reboot while a disk of a pool is being replaced,
// its copies are compared or made anew (BUG-397): it may take hours, and btrfs
// begins again after a restart. Also while a backup or a restore runs (BUG-877).
type PoolVeto struct {
	// Command prints what the pools are busy with, or nothing. The Desktop
	// edition has no pools and no such program.
	Command []string
}

// Busy implements Vetoer.
func (v PoolVeto) Busy(ctx context.Context) (bool, string, error) {
	out, err := exec.CommandContext(ctx, v.Command[0], v.Command[1:]...).Output()
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return false, "", nil
	case err != nil:
		return false, "", fmt.Errorf("the state of the pools is not known: %w", err)
	}
	reason := strings.TrimSpace(string(out))
	return reason != "", reason, nil
}
