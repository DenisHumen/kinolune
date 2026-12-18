// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/updated/internal/fakebootc"
	"github.com/DenisHumen/kinolune/distro/updated/internal/rollout"
)

// fakeRollout answers from a manifest the test changes.
type fakeRollout struct {
	mu      sync.Mutex
	m       *rollout.Manifest
	machine string
}

func (f *fakeRollout) set(percent int, halt bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.m = &rollout.Manifest{Version: 1, Channel: "stable", Digest: v2.Digest, Percent: percent, Halt: halt, IssuedAt: time.Unix(1, 0)}
}

func (f *fakeRollout) Decide(_ context.Context, channel, digest string) rollout.Decision {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.m == nil || channel != f.m.Channel {
		return rollout.Decision{Reason: rollout.ReasonNoManifest}
	}
	return f.m.Decide(f.machine, digest)
}

// machineAt finds a machine id whose cohort for v2 is (not) below 50.
func machineAt(inside bool) string {
	for i := 0; ; i++ {
		id := fmt.Sprintf("machine-%d", i)
		if (rollout.Cohort(id, v2.Digest) < 50) == inside {
			return id
		}
	}
}

func newRolloutEnv(t *testing.T, inside bool) (*env, *fakeRollout) {
	t.Helper()
	r := &fakeRollout{machine: machineAt(inside)}
	e := &env{t: t, dir: t.TempDir(), clk: &clock{t: day(14, 0)}, veto: &fakeVeto{}}
	e.fb = fakebootc.New(ref, v1)
	e.onReboot = e.fb.Boot
	e.cfgHook = func(c *Config) { c.Rollout = r }
	e.restart()
	return e, r
}

// DIST-012: a device outside the released share neither downloads nor
// installs the update; once the share reaches it, it does both.
func TestDeviceOutsideTheCohortDoesNotUpdate(t *testing.T) {
	e, r := newRolloutEnv(t, false)
	r.set(50, false)
	e.fb.Publish(ref, v2)
	ctx := context.Background()

	e.a.Tick(ctx, e.clk.Now())
	e.clk.Set(day(3, 10).AddDate(0, 0, 1))
	e.a.Tick(ctx, e.clk.Now())
	if e.called("upgrade --download-only") || e.reboots.Load() != 0 {
		t.Fatalf("updated outside its cohort: %v", e.fb.CallList())
	}
	st := e.a.Status(ctx)
	if st.Update.State != PhaseAvailable || st.Update.Rollout == nil || st.Update.Rollout.Reason != rollout.ReasonCohort {
		t.Fatalf("status %+v rollout %+v", st.Update.State, st.Update.Rollout)
	}

	r.set(100, false)
	e.a.Tick(ctx, e.clk.Now())
	if e.reboots.Load() != 1 || e.fb.Booted() != v2.Digest {
		t.Fatalf("not updated at 100%%: reboots %d, calls %v", e.reboots.Load(), e.fb.CallList())
	}
}

// Inside the share: updated as before. Another digest in the registry than
// the manifest releases is not installed.
func TestDeviceInsideTheCohortUpdatesOnlyTheReleasedDigest(t *testing.T) {
	e, r := newRolloutEnv(t, true)
	r.set(50, false)
	e.fb.Publish(ref, v3) // the tag moved past the manifest
	ctx := context.Background()
	e.a.Tick(ctx, e.clk.Now())
	if e.called("upgrade --download-only") {
		t.Fatal("downloaded a digest the manifest does not release")
	}
	if d := e.a.Status(ctx).Update.Rollout; d == nil || d.Reason != rollout.ReasonNotReleased {
		t.Fatalf("rollout %+v", d)
	}

	e.fb.Publish(ref, v2)
	e.clk.Set(day(21, 0))
	e.a.Tick(ctx, e.clk.Now())
	e.clk.Set(day(3, 10).AddDate(0, 0, 1))
	e.a.Tick(ctx, e.clk.Now())
	if e.reboots.Load() != 1 || e.fb.Booted() != v2.Digest {
		t.Fatalf("reboots %d booted %s calls %v", e.reboots.Load(), e.fb.Booted(), e.fb.CallList())
	}
}

// halt stops the rollout: a downloaded update is not installed in the
// window, not even by «Update now»; lifted, it goes on.
func TestHaltStopsTheRollout(t *testing.T) {
	e, r := newRolloutEnv(t, true)
	r.set(100, false)
	e.fb.Publish(ref, v2)
	ctx := context.Background()
	e.a.Tick(ctx, e.clk.Now())
	if e.state() != PhaseDownloaded {
		t.Fatalf("state %s", e.state())
	}

	r.set(100, true)
	e.clk.Set(day(3, 10).AddDate(0, 0, 1))
	e.a.Tick(ctx, e.clk.Now())
	if e.reboots.Load() != 0 {
		t.Fatal("installed a halted update in the window")
	}
	if _, err := e.a.Apply("now"); !errors.Is(err, ErrHalted) {
		t.Fatalf("apply now under halt: %v", err)
	}
	e.a.Wait()
	if e.reboots.Load() != 0 {
		t.Fatal("rebooted under halt")
	}

	r.set(100, false)
	e.a.Tick(ctx, e.clk.Now())
	if e.reboots.Load() != 1 || e.fb.Booted() != v2.Digest {
		t.Fatalf("not resumed: reboots %d calls %v", e.reboots.Load(), e.fb.CallList())
	}
}

// The user's «install in the window» does not wait for the cohort; a halt
// still stops it.
func TestUserRequestSkipsTheCohortButNotAHalt(t *testing.T) {
	e, r := newRolloutEnv(t, false)
	r.set(10, false)
	e.fb.Publish(ref, v2)
	ctx := context.Background()
	e.a.Tick(ctx, e.clk.Now())
	if e.called("upgrade --download-only") {
		t.Fatal("downloaded outside the cohort")
	}
	if _, err := e.a.Apply("maintenance"); err != nil {
		t.Fatal(err)
	}
	e.clk.Set(day(15, 0))
	e.a.Tick(ctx, e.clk.Now())
	if e.state() != PhaseDownloaded {
		t.Fatalf("not downloaded on request: %s", e.state())
	}
	r.set(10, true)
	e.clk.Set(day(3, 10).AddDate(0, 0, 1))
	e.a.Tick(ctx, e.clk.Now())
	if e.reboots.Load() != 0 {
		t.Fatal("halt ignored for a user request")
	}
	r.set(10, false)
	e.a.Tick(ctx, e.clk.Now())
	if e.reboots.Load() != 1 {
		t.Fatalf("user request not applied: %v", e.fb.CallList())
	}
}

// No manifest (unreachable, not signed): automatic updates wait; the
// user can still update.
func TestNoManifestHoldsOnlyAutomaticUpdates(t *testing.T) {
	e, r := newRolloutEnv(t, true)
	_ = r // no manifest set
	e.fb.Publish(ref, v2)
	ctx := context.Background()
	e.a.Tick(ctx, e.clk.Now())
	if e.called("upgrade --download-only") {
		t.Fatal("updated without a manifest")
	}
	if _, err := e.a.Apply("now"); err != nil {
		t.Fatal(err)
	}
	e.a.Wait()
	if e.reboots.Load() != 1 {
		t.Fatalf("user update blocked: %v", e.fb.CallList())
	}
}
