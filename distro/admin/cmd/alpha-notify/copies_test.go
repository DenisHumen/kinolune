// SPDX-License-Identifier: MPL-2.0

package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type units struct {
	out string
	err error
}

func (u units) Run(_ context.Context, _, name string, args ...string) (string, error) {
	if name != "systemctl" || args[0] != "show" {
		return "", nil
	}
	return u.out, u.err
}

func unit(id, state string) string { return "Id=" + id + "\nActiveState=" + state + "\n\n" }

// BUG-877: the nightly update must not restart the server in the middle of a
// backup or of a restore.
func TestBusyWithCopies(t *testing.T) {
	for name, tc := range map[string]struct{ out, want string }{
		"nothing runs":        {"", ""},
		"a backup":            {unit("alpha-backup@ab12.service", "activating"), "alpha-backup@ab12.service: running\n"},
		"it is being stopped": {unit("alpha-backup@ab12.service", "deactivating"), "alpha-backup@ab12.service: running\n"},
		"over, or failed":     {unit("alpha-backup@ab12.service", "failed") + unit("alpha-restore@cd34.service", "inactive"), ""},
		"two at once": {unit("alpha-backup@ab12.service", "activating") + unit("alpha-restore@cd34.service", "activating"),
			"alpha-restore@cd34.service: running\nalpha-backup@ab12.service: running\n"},
	} {
		var b bytes.Buffer
		err := busy(context.Background(), units{out: strings.TrimSuffix(tc.out, "\n")}, &b, time.Hour, filepath.Join(t.TempDir(), "held"))
		if err != nil || b.String() != tc.want {
			t.Errorf("%s: %q %v, want %q", name, b.String(), err, tc.want)
		}
	}
	// Not known: the agent is told so and waits.
	if err := busy(context.Background(), units{err: errors.New("no bus")}, &bytes.Buffer{}, time.Hour, filepath.Join(t.TempDir(), "held")); err == nil {
		t.Error("systemd did not answer, and nothing was said")
	}
}

// A backup in every window, a new one each night or the same for weeks, must
// not keep the updates away for ever.
func TestBackupsHoldAnUpdateThreeDays(t *testing.T) {
	held := filepath.Join(t.TempDir(), "held")
	waits := func(up time.Duration, id string) bool {
		var b bytes.Buffer
		if err := busy(context.Background(), units{out: unit(id, "activating")}, &b, up, held); err != nil {
			t.Fatal(err)
		}
		return b.Len() > 0
	}
	const day = 24 * time.Hour
	for night := range 4 {
		if up := 10*day + time.Duration(night)*day; !waits(up, "alpha-backup@ab12.service") {
			t.Errorf("night %d: the backup is cut off", night)
		}
	}
	// The agent looks a second time right before the restart.
	for _, up := range []time.Duration{13*day + time.Minute, 13*day + 2*time.Minute} {
		if waits(up, "alpha-backup@cd34.service") {
			t.Error("after three days the update still waits")
		}
	}
	if !waits(13*day+3*time.Minute, "alpha-restore@cd34.service") {
		t.Error("a restore is waited for to the end")
	}
	if !waits(40*day, "alpha-backup@ab12.service") {
		t.Error("the next update does not wait at all")
	}
	// Left from before a restart, or damaged: it counts from now.
	for _, old := range []string{"999999999999999999 999999999999999999", "x"} {
		if err := os.WriteFile(held, []byte(old), 0o600); err != nil {
			t.Fatal(err)
		}
		if !waits(time.Hour, "alpha-backup@ab12.service") {
			t.Errorf("stamp %q: the backup is cut off", old)
		}
	}
}
