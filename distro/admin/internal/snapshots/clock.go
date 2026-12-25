// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// A NAS without the Internet lives by its own clock, and a dead battery or a
// typing error in the firmware gives any date. clockJump is how far the date
// may go forward between two runs before it is doubted (a NAS that was off).
const (
	clockJump = 60 * 24 * time.Hour
	clockBack = time.Hour
)

// clockFloor: no NAS with this code was running earlier.
var clockFloor = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)

func (m *Manager) synced(ctx context.Context) bool {
	if m.Synced != nil {
		return m.Synced()
	}
	out, err := m.run(ctx, "timedatectl", "show", "-p", "NTPSynchronized", "--value")
	return err == nil && strings.TrimSpace(out) == "yes"
}

// ClockOK: the date may be used to decide what is old and what is due. It is
// believed when it comes from the network, or when it goes on from the last
// run. Otherwise a notice asks the owner, and AcceptClock is their answer.
func (m *Manager) ClockOK(ctx context.Context) bool {
	now := m.now()
	var last time.Time
	if b, err := os.ReadFile(m.clockFile()); err == nil {
		last, _ = time.Parse(time.RFC3339, strings.TrimSpace(string(b)))
	}
	ok := now.After(clockFloor) && (last.IsZero() || now.After(last.Add(-clockBack)) && now.Before(last.Add(clockJump)))
	if !ok && !m.synced(ctx) {
		m.log().Error("the clock is not believed", "now", now, "last run", last)
		m.Notices.raise(notify.Notice{Key: "clock", Code: notify.CodeClockWrong, Level: notify.Critical,
			Params: map[string]string{"now": now.Local().Format("2006-01-02 15:04"), "last": last.Local().Format("2006-01-02")}})
		return false
	}
	if err := m.AcceptClock(); err != nil {
		m.log().Error("the date of this run is not kept", "err", err)
	}
	return true
}

func (m *Manager) clockFile() string { return filepath.Join(m.Dir, "clock") }

// AcceptClock: the date now is right (an administrator asked for a version
// or a copy now, after reading the notice).
func (m *Manager) AcceptClock() error {
	if err := os.MkdirAll(m.Dir, 0o700); err != nil {
		return err
	}
	if err := samba.WriteAtomic(m.clockFile(), []byte(m.now().UTC().Format(time.RFC3339)+"\n"), 0o600); err != nil {
		return err
	}
	m.Notices.resolve("clock")
	return nil
}
