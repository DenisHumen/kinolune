// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"syscall"
	"time"
)

// Wait of Flock until the context ends.
const Forever = time.Duration(-1)

// lockWait: how long a request of the page waits for another change. The
// hourly run gives the lock back between its steps, so this is rarely long.
const lockWait = 20 * time.Second

// Flock runs f holding the lock file at path. It asks again for up to wait
// (Forever: until ctx ends) and then says ErrBusy: a blocking flock would
// outlive the request, and a stop signal too.
func Flock(ctx context.Context, path string, wait time.Duration, f func() error) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	lf, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	defer lf.Close()
	for start := time.Now(); ; {
		err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return f()
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) && !errors.Is(err, syscall.EINTR) {
			return err
		}
		if wait >= 0 && time.Since(start) >= wait {
			return fmt.Errorf("%w: another operation is running", ErrBusy)
		}
		select {
		case <-ctx.Done():
			if errors.Is(ctx.Err(), context.DeadlineExceeded) {
				return fmt.Errorf("%w: another operation is running", ErrBusy)
			}
			return ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

func (m *Manager) lockFile() string { return filepath.Join(m.Paths.Work, "snapshots.lock") }

// Locked runs f as the only change to snapshots on this machine; ErrBusy
// when another one does not end soon.
func (m *Manager) Locked(ctx context.Context, f func() error) error {
	return Flock(ctx, m.lockFile(), lockWait, f)
}
