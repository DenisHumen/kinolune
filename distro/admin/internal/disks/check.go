// SPDX-License-Identifier: MPL-2.0

package disks

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
)

// Runner runs a system command; its output comes along with an error too.
type Runner interface {
	Run(ctx context.Context, stdin string, name string, args ...string) (string, error)
}

// ErrNoCheck: the disk (or the bridge it hangs on) has no check of its own.
var ErrNoCheck = errors.New("the disk cannot check itself")

// ErrBad: the check found that the disk is failing.
var ErrBad = errors.New("the check found a fault")

// Check is how the disk's own check is doing.
type Check struct {
	Can     bool
	Running bool
	// Done of the running one, 0–1.
	Done float64
	// Bad: the last one that was finished found a fault; Words of the disk.
	Bad   bool
	Words string
	// Minutes a whole check takes, 0: not told.
	Minutes int
}

type smart struct {
	ATA struct {
		SelfTest struct {
			Status struct {
				Value     int    `json:"value"`
				String    string `json:"string"`
				Remaining *int   `json:"remaining_percent"`
			} `json:"status"`
			Minutes struct {
				Short    int `json:"short"`
				Extended int `json:"extended"`
			} `json:"polling_minutes"`
		} `json:"self_test"`
		Can struct {
			SelfTests bool `json:"self_tests_supported"`
		} `json:"capabilities"`
	} `json:"ata_smart_data"`
	NVMeCan struct {
		SelfTest bool `json:"self_test"`
	} `json:"nvme_optional_admin_commands"`
	NVMe *struct {
		Now struct {
			Value int `json:"value"`
		} `json:"current_self_test_operation"`
		Done  int `json:"current_self_test_completion_percent"`
		Table []struct {
			Result struct {
				Value  int    `json:"value"`
				String string `json:"string"`
			} `json:"self_test_result"`
		} `json:"table"`
	} `json:"nvme_self_test_log"`
}

// Ask the disk how its check is doing. smartctl ends with an error for many
// things that are none (an old entry in the log of the disk): only what it
// says counts.
func Ask(ctx context.Context, run Runner, device string) (Check, error) {
	out, err := run.Run(ctx, "", "smartctl", "-j", "-c", "-l", "selftest", device)
	var s smart
	// What it says to people may stand before.
	if e := json.Unmarshal([]byte(out[max(strings.IndexByte(out, '{'), 0):]), &s); e != nil {
		return Check{}, fmt.Errorf("smartctl %s: %w", device, errors.Join(err, e))
	}
	return s.check(), nil
}

func (s smart) check() Check {
	t := s.ATA.SelfTest
	c := Check{Can: s.ATA.Can.SelfTests || s.NVMeCan.SelfTest || s.NVMe != nil, Minutes: t.Minutes.Extended}
	if s.ATA.Can.SelfTests {
		// The high half says how it ended: 0 well, 1 stopped, 2 cut off by a
		// restart, 3–8 a fault, 15 it runs.
		switch v := t.Status.Value >> 4; {
		case v == 15:
			c.Running = true
			if t.Status.Remaining != nil {
				c.Done = 1 - float64(*t.Status.Remaining)/100
			}
		case v >= 3 && v <= 8:
			c.Bad, c.Words = true, t.Status.String
		}
	} else if n := s.NVMe; n != nil {
		if n.Now.Value != 0 {
			c.Running, c.Done = true, float64(n.Done)/100
		} else if len(n.Table) > 0 {
			if r := n.Table[0].Result; r.Value >= 5 && r.Value <= 7 {
				c.Bad, c.Words = true, r.String
			}
		}
	}
	return c
}

// RunCheck starts the disk's own check, or joins the one that runs, and stays
// until it ends. full reads the whole disk: hours. The disk does it between
// other work; when ctx ends it is told to stop.
func RunCheck(ctx context.Context, run Runner, device string, full bool, every time.Duration, progress func(float64)) error {
	c, err := Ask(ctx, run, device)
	if err != nil {
		return err
	}
	if !c.Can {
		return ErrNoCheck
	}
	if !c.Running {
		kind := "short"
		if full {
			kind = "long"
		}
		if out, err := run.Run(ctx, "", "smartctl", "-t", kind, device); err != nil {
			// Warnings about the health of the disk end it with an error as well.
			if c, e := Ask(ctx, run, device); e != nil || !c.Running {
				return fmt.Errorf("the check did not begin: %w: %s", err, out)
			}
		}
	}
	silent := 0
	for first := true; ; first = false {
		select {
		case <-ctx.Done():
			_, _ = run.Run(context.WithoutCancel(ctx), "", "smartctl", "-X", device)
			return ctx.Err()
		case <-time.After(every):
		}
		c, err := Ask(ctx, run, device)
		switch {
		case ctx.Err() != nil:
			continue
		case err != nil:
			// Busy, or taken out.
			if silent++; silent > 10 {
				return err
			}
			continue
		case c.Running:
			silent = 0
			progress(c.Done)
			continue
		case c.Bad:
			return fmt.Errorf("%w: %s", ErrBad, c.Words)
		case first && full:
			// Some say a moment too late that they have begun.
			continue
		}
		return nil
	}
}
