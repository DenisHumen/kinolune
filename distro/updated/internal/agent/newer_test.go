// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"context"
	"testing"

	"github.com/DenisHumen/kinolune/distro/updated/internal/fakebootc"
	"github.com/DenisHumen/kinolune/distro/updated/internal/rollout"
	"github.com/DenisHumen/kinolune/distro/updated/internal/settings"
)

// BUG-380: a newer version comes out while another one is downloaded and
// waits for the restart.

var v4 = fakebootc.Image{Digest: "sha256:v4", Version: "45.20261124.1"}

// night is the maintenance window of the day after the test starts.
func night(e *env) { e.clk.Set(day(3, 10).AddDate(0, 0, 1)) }

// evening is seven hours later: time for the next check, no window yet.
func evening(e *env) { e.clk.Set(day(21, 0)) }

func (e *env) tick() { e.a.Tick(context.Background(), e.clk.Now()) }

// waiting downloads v2 by the scheduler and then publishes v3.
func waiting(t *testing.T, auto settings.AutoMode) *env {
	t.Helper()
	e := newEnv(t, ref)
	e.settings(settings.Patch{Auto: ptr(settings.AutoDownload)})
	e.fb.Publish(ref, v2)
	e.tick()
	if got := e.state(); got != PhaseDownloaded {
		t.Fatalf("setup: state = %s", got)
	}
	e.settings(settings.Patch{Auto: ptr(auto)})
	e.fb.Publish(ref, v3)
	return e
}

func (e *env) check() {
	e.t.Helper()
	if _, err := e.a.Check(); err != nil {
		e.t.Fatal(err)
	}
	e.a.Wait()
}

func (e *env) wantOffer(state string, img fakebootc.Image, staged string) {
	e.t.Helper()
	st := e.a.Status(context.Background())
	if st.Update.State != state || st.Update.Available == nil || st.Update.Available.Digest != img.Digest {
		e.t.Fatalf("state %s, available %+v, want %s %s", st.Update.State, st.Update.Available, state, img.Digest)
	}
	got := ""
	if st.Staged != nil {
		got = st.Staged.Digest
	}
	if got != staged {
		e.t.Fatalf("staged %q, want %q", got, staged)
	}
}

func TestNewerVersionIsShownAndTakesThePlaceOfTheDownloadedOne(t *testing.T) {
	e := waiting(t, settings.AutoOff)
	e.check()
	e.wantOffer(PhaseAvailable, v3, v2.Digest) // both are named: v3 is out, v2 is here

	if _, err := e.a.Download(); err != nil {
		t.Fatal(err)
	}
	e.a.Wait()
	e.wantOffer(PhaseDownloaded, v3, v3.Digest)
	if st := e.a.Status(context.Background()); !st.Staged.DownloadOnly || e.reboots.Load() != 0 {
		t.Fatalf("the newer one must wait like the old one did: %+v", st.Staged)
	}

	// Once more: v4 after v3.
	e.fb.Publish(ref, v4)
	e.check()
	e.wantOffer(PhaseAvailable, v4, v3.Digest)
	if _, err := e.a.Apply("now"); err != nil {
		t.Fatal(err)
	}
	e.a.Wait()
	if e.fb.Booted() != v4.Digest || e.reboots.Load() != 1 {
		t.Fatalf("booted %s, reboots %d", e.fb.Booted(), e.reboots.Load())
	}
}

func TestSchedulerInstallsTheNewestAtNight(t *testing.T) {
	e := waiting(t, settings.AutoInstall)
	evening(e)
	e.tick()
	e.wantOffer(PhaseDownloaded, v3, v3.Digest)
	night(e)
	e.tick()
	if e.fb.Booted() != v3.Digest || e.reboots.Load() != 1 {
		t.Fatalf("booted %s, reboots %d", e.fb.Booted(), e.reboots.Load())
	}
}

func TestOldBootcTakesTheNewerVersionToo(t *testing.T) {
	e := waiting(t, settings.AutoInstall)
	e.fb.OldBootc = true
	evening(e)
	e.tick()
	e.wantOffer(PhaseDownloaded, v3, v3.Digest)
}

// The version the person asked to install in the window is the one that is
// installed; the newer one is offered after it.
func TestVersionChosenByThePersonStays(t *testing.T) {
	e := waiting(t, settings.AutoDownload)
	if _, err := e.a.Apply("maintenance"); err != nil {
		t.Fatal(err)
	}
	evening(e)
	e.tick()
	e.wantOffer(PhaseDownloaded, v2, v2.Digest)
	e.restart() // the choice survives a restart of the agent
	night(e)
	e.tick()
	if e.fb.Booted() != v2.Digest || e.reboots.Load() != 1 {
		t.Fatalf("booted %s, reboots %d", e.fb.Booted(), e.reboots.Load())
	}
	e.restart()
	e.check()
	e.wantOffer(PhaseAvailable, v3, "")
}

// Taking the request back lets the newer version in.
func TestCancelledChoiceGivesWay(t *testing.T) {
	e := waiting(t, settings.AutoDownload)
	e.a.Apply("maintenance")
	evening(e)
	e.tick()
	e.a.CancelPending()
	e.wantOffer(PhaseAvailable, v3, v2.Digest)
	e.tick()
	e.wantOffer(PhaseDownloaded, v3, v3.Digest)
}

// Asked for v2 before it was downloaded, and the tag moved to v3 meanwhile:
// v3 is not installed in the name of v2, and the person is told.
func TestRequestIsNotFilledWithAnotherVersion(t *testing.T) {
	e := newEnv(t, ref)
	e.settings(settings.Patch{Auto: ptr(settings.AutoOff)})
	e.fb.Publish(ref, v2)
	e.check()
	e.a.Apply("maintenance")
	e.fb.Publish(ref, v3)
	e.tick()
	night(e)
	e.tick()
	if e.reboots.Load() != 0 {
		t.Fatalf("installed %s instead of the version asked for", e.fb.Booted())
	}
	st := e.a.Status(context.Background())
	if st.Update.PendingApply || st.Update.LastError == nil || st.Update.LastError.Op != OpApply {
		t.Fatalf("the request is dropped silently or not at all: %+v", st.Update)
	}
}

// An update that is on its way (unlocked: any restart installs it) stays.
func TestStagedVersionIsNotReplaced(t *testing.T) {
	e := waiting(t, settings.AutoInstall)
	e.veto.set(vetoAnswer{}, vetoAnswer{busy: true}) // free, then a film starts
	night(e)
	e.fb.Publish(ref, v2) // nothing new yet
	e.tick()
	if got := e.state(); got != PhaseStaged {
		t.Fatalf("setup: %s", got)
	}
	e.fb.Publish(ref, v3)
	e.check()
	e.wantOffer(PhaseStaged, v2, v2.Digest)
}

// The other channel is staged: what the old channel offers is not «newer».
func TestOldChannelDoesNotReplaceTheNewOne(t *testing.T) {
	e := waiting(t, settings.AutoDownload)
	const beta = "ghcr.io/denishumen/alpha-os:beta"
	e.fb.Publish(beta, v4)
	e.check()
	e.settings(settings.Patch{Channel: ptr("beta")})
	e.wantOffer(PhaseStaged, v4, v4.Digest)
	e.tick()
	e.wantOffer(PhaseStaged, v4, v4.Digest)
}

// The newer version was found and then withdrawn: it is asked for once, not
// every minute, and the downloaded one is offered again.
func TestWithdrawnVersionIsForgotten(t *testing.T) {
	e := waiting(t, settings.AutoDownload)
	e.check()
	e.fb.Publish(ref, v2)
	before := e.count("upgrade --download-only")
	for range 3 {
		e.tick()
	}
	if n := e.count("upgrade --download-only") - before; n != 1 {
		t.Fatalf("asked %d times", n)
	}
	e.wantOffer(PhaseDownloaded, v2, v2.Digest)

	// «Install now» on a withdrawn version does not install the older one.
	e.check()
	if _, err := e.a.Apply("now"); err != nil {
		t.Fatal(err)
	}
	e.a.Wait()
	if st := e.a.Status(context.Background()); e.reboots.Load() != 0 || st.Update.LastError == nil {
		t.Fatalf("reboots %d, error %+v", e.reboots.Load(), st.Update.LastError)
	}
}

// The newer version cannot be downloaded (no space): the one that is here is
// still installed at night, the machine is not stuck on the old system.
func TestFailedDownloadKeepsTheDownloadedVersion(t *testing.T) {
	e := waiting(t, settings.AutoInstall)
	e.fb.SetFail("upgrade --download-only", "error: No space left on device")
	evening(e)
	e.tick()
	e.wantOffer(PhaseDownloaded, v2, v2.Digest)
	if st := e.a.Status(context.Background()); st.Update.LastError == nil || st.Update.LastError.Op != OpDownload {
		t.Fatalf("the failure is not shown: %+v", st.Update.LastError)
	}
	night(e)
	e.tick() // tries the newer one again
	e.clk.Set(e.clk.Now().Add(1e9 * 60))
	e.tick()
	if e.fb.Booted() != v2.Digest {
		t.Fatalf("booted %s, calls %v", e.fb.Booted(), e.fb.CallList())
	}
}

// A halted version does not stand in the way of the fixed one, also when the
// person had asked for the halted one.
func TestHaltedVersionGivesWay(t *testing.T) {
	for _, asked := range []bool{false, true} {
		e, r := newRolloutEnv(t, true)
		r.set(100, false)
		e.fb.Publish(ref, v2)
		e.tick()
		if asked {
			e.a.Apply("maintenance")
		}
		r.set(100, true)
		night(e)
		e.tick()
		if e.reboots.Load() != 0 {
			t.Fatal("installed a halted version")
		}
		e.fb.Publish(ref, v3)
		r.mu.Lock()
		r.m = &rollout.Manifest{Version: 1, Channel: "stable", Digest: v3.Digest, Percent: 100}
		r.mu.Unlock()
		e.clk.Set(e.clk.Now().Add(20 * 60 * 1e9))
		e.check()
		e.tick()
		if e.fb.Booted() != v3.Digest || e.reboots.Load() != 1 {
			t.Fatalf("asked %v: booted %s, calls %v", asked, e.fb.Booted(), e.fb.CallList())
		}
	}
}

// The share of the newer version has not reached this device: it stays as it
// is, nothing newer is downloaded.
func TestNewerVersionWaitsForItsShare(t *testing.T) {
	e, r := newRolloutEnv(t, true)
	r.set(100, false)
	e.fb.Publish(ref, v2)
	e.tick()
	e.fb.Publish(ref, v3)
	evening(e)
	e.tick()
	e.wantOffer(PhaseAvailable, v3, v2.Digest)
	if n := e.count("upgrade --download-only"); n != 1 {
		t.Fatalf("downloaded outside its share: %d", n)
	}
}
