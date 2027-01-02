// SPDX-License-Identifier: MPL-2.0

package agent

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/updated/internal/fakebootc"
	"github.com/DenisHumen/kinolune/distro/updated/internal/settings"
	"github.com/DenisHumen/kinolune/distro/updated/internal/varsnap"
)

// BUG-387: the tag of the channel points to a build older than the running
// one, as after an install from an ISO newer than the last release.
// BUG-392: a version that did not hold comes back every night.

var (
	november = fakebootc.Image{Digest: "sha256:nov", Version: "45.20261101.9", Built: "2026-11-01T09:14:20Z"}
	december = fakebootc.Image{Digest: "sha256:dec", Version: "45.20261225.7", Built: "2026-12-25T09:25:03.034584739Z"}
	undated  = fakebootc.Image{Digest: "sha256:undated", Version: "45.1", Built: fakebootc.NoDate}
)

func (e *env) status() Status { return e.a.Status(context.Background()) }

// nights lets the scheduler work through the next n maintenance windows, one
// step a minute as on a device, with a check every evening. A restart of the
// machine starts the agent anew.
func (e *env) nights(n int) {
	step := func(t time.Time) {
		e.clk.Set(t)
		before := e.reboots.Load()
		e.tick()
		if e.reboots.Load() != before {
			e.restart()
		}
	}
	for range n {
		now := e.clk.Now()
		evening := time.Date(now.Year(), now.Month(), now.Day(), 21, 0, 0, 0, time.UTC)
		step(evening)
		for m := range 120 {
			step(evening.Add(6*time.Hour + time.Duration(m)*time.Minute))
		}
	}
}

func (e *env) apply() error {
	e.t.Helper()
	if _, err := e.a.Apply("now"); err != nil {
		return err
	}
	e.a.Wait()
	if le := e.status().Update.LastError; le != nil {
		return errors.New(le.Message)
	}
	return nil
}

func TestAnOlderBuildInTheChannelIsNeverInstalledByItself(t *testing.T) {
	e := newEnv(t, ref) // automatic updates are on by default
	e.fb.Publish(ref, november)
	e.nights(3)
	if e.fb.Booted() != v1.Digest || e.reboots.Load() != 0 || e.called("upgrade --download-only") || e.called("upgrade") {
		t.Fatalf("booted %s after %d restarts, calls %v", e.fb.Booted(), e.reboots.Load(), e.fb.CallList())
	}
	st := e.status().Update
	if st.State != PhaseUpToDate || st.Available != nil || st.Older == nil || st.Older.Digest != november.Digest {
		t.Fatalf("the status must say that the channel is older: %+v", st)
	}
	// «Update now» without saying more does not go back either.
	if err := e.apply(); err == nil || e.fb.Booted() != v1.Digest {
		t.Fatalf("err %v, booted %s", err, e.fb.Booted())
	}
	if le := e.status().Update.LastError; le.Code != CodeOlder || le.Version != november.Version {
		t.Fatalf("%+v", le)
	}
	// A real update comes: everything goes on as usual.
	e.fb.Publish(ref, december)
	e.nights(1)
	if e.fb.Booted() != december.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
	if st := e.status().Update; st.Older != nil {
		t.Fatalf("older %+v", st.Older)
	}
}

func TestAPersonCanGoBackToTheChannel(t *testing.T) {
	e := newEnv(t, ref)
	if err := e.a.AllowOlder(); !errors.Is(err, ErrNoUpdate) {
		t.Fatalf("nothing older: %v", err)
	}
	e.fb.Publish(ref, november)
	e.check()
	if err := e.a.AllowOlder(); err != nil {
		t.Fatal(err)
	}
	if err := e.apply(); err != nil {
		t.Fatal(err)
	}
	e.restart()
	if e.fb.Booted() != november.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
	// The permission was for that build only.
	e.fb.Publish(ref, fakebootc.Image{Digest: "sha256:oct", Version: "45.20261001.1", Built: "2026-10-01T00:00:00Z"})
	e.nights(1)
	if e.fb.Booted() != november.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
}

// The tag moves back after the check: what was agreed to is not what arrives.
func TestTheTagMovesBackBeforeTheDownload(t *testing.T) {
	e := newEnv(t, ref)
	e.fb.Publish(ref, december)
	e.check()
	e.fb.Publish(ref, november)
	if err := e.apply(); err == nil || e.reboots.Load() != 0 {
		t.Fatalf("err %v, restarts %d", err, e.reboots.Load())
	}
	// The person restarts the machine for another reason.
	e.fb.Boot()
	e.restart()
	if e.fb.Booted() != v1.Digest {
		t.Fatalf("a restart installed the older build: %s", e.fb.Booted())
	}
	e.nights(2)
	if e.fb.Booted() != v1.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
	e.fb.Publish(ref, december)
	e.nights(1)
	if e.fb.Booted() != december.Digest {
		t.Fatalf("the update after it: booted %s", e.fb.Booted())
	}
}

func TestABuildWithoutADateWaitsForThePerson(t *testing.T) {
	e := newEnv(t, ref)
	e.fb.Publish(ref, undated)
	e.nights(2)
	if e.fb.Booted() != v1.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
	if st := e.status().Update; st.State != PhaseAvailable || st.Older != nil {
		t.Fatalf("%+v", st)
	}
	if err := e.apply(); err != nil || e.fb.Booted() != undated.Digest {
		t.Fatalf("err %v, booted %s", err, e.fb.Booted())
	}
}

// broken makes v2 fail its health checks: the machine starts it, the agent
// runs there, greenboot goes back.
func broken(t *testing.T) *env {
	t.Helper()
	e := newEnv(t, ref)
	e.onReboot = func() { e.fb.GreenbootRollback() }
	e.fb.Publish(ref, v2)
	return e
}

func TestAVersionThatFailedIsNotInstalledAgainByItself(t *testing.T) {
	e := broken(t)
	e.nights(3)
	if n := e.reboots.Load(); n != 1 {
		t.Fatalf("%d attempts of the broken version, want 1", n)
	}
	st := e.status()
	if !st.Update.Failed || st.Update.Available == nil || st.Update.Available.Digest != v2.Digest || st.LastApply.Result != "not-booted" {
		t.Fatalf("the person must see it: %+v %+v", st.Update, st.LastApply)
	}
	// The next version is another matter.
	e.onReboot = e.fb.Boot
	e.fb.Publish(ref, v3)
	e.nights(1)
	if e.fb.Booted() != v3.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
}

// varGoesBack is a device with the @var layout: the snapshot of /var holds the
// state of the agent as well, and a version that did not hold takes it back.
type varGoesBack struct {
	fakeVarSnap
	e     *env
	state []byte
	back  bool // the next start of the machine finds the old /var
}

func (v *varGoesBack) Prepare(ctx context.Context, p varsnap.Pending) (varsnap.Pending, error) {
	p, err := v.fakeVarSnap.Prepare(ctx, p)
	if err == nil {
		v.state, _ = os.ReadFile(filepath.Join(v.e.dir, "state.json"))
	}
	return p, err
}

// boot is alpha-var-restore.service: it runs before the new agent starts. Not
// at the restart itself: the old agent still writes its state then.
func (v *varGoesBack) boot() {
	if !v.back {
		return
	}
	v.back = false
	if err := os.WriteFile(filepath.Join(v.e.dir, "state.json"), v.state, 0o600); err != nil {
		v.e.t.Fatal(err)
	}
	last := v.prepared[len(v.prepared)-1]
	v.st.Pending = nil
	v.st.LastRestore = &varsnap.Restore{Snapshot: last.Snapshot, Version: last.ToVersion}
}

func varEnvThatGoesBack(t *testing.T) *env {
	t.Helper()
	e := newEnv(t, ref)
	v := &varGoesBack{e: e}
	e.cfgHook = func(c *Config) { v.boot(); c.VarSnap = v }
	e.restart()
	e.onReboot = func() { e.fb.GreenbootRollback(); v.back = true }
	e.fb.Publish(ref, v2)
	return e
}

func TestTheFailureIsRememberedAlthoughVarGoesBack(t *testing.T) {
	e := varEnvThatGoesBack(t)
	e.nights(3)
	if n := e.reboots.Load(); n != 1 {
		t.Fatalf("%d attempts of the broken version, want 1", n)
	}
	if st := e.status(); !st.Update.Failed || st.LastApply == nil || st.LastApply.Result != "not-booted" {
		t.Fatalf("%+v %+v", st.Update, st.LastApply)
	}
}

func TestARequestForTheWindowIsNotRepeatedAfterAFailure(t *testing.T) {
	e := varEnvThatGoesBack(t)
	e.settings(settings.Patch{Auto: ptr(settings.AutoOff)})
	e.check()
	if _, err := e.a.Apply("maintenance"); err != nil {
		t.Fatal(err)
	}
	e.nights(3)
	if n := e.reboots.Load(); n != 1 || e.status().Update.PendingApply {
		t.Fatalf("%d attempts, want 1; pending %v", n, e.status().Update.PendingApply)
	}
}

func TestNoSnapshotLeavesTheRequest(t *testing.T) {
	e, vs, _ := newVarEnv(t)
	vs.err = errors.New("no space")
	e.fb.Publish(ref, v2)
	e.check()
	if _, err := e.a.Apply("maintenance"); err != nil {
		t.Fatal(err)
	}
	e.nights(1)
	if st := e.status(); e.reboots.Load() != 0 || !st.Update.PendingApply || st.LastApply != nil {
		t.Fatalf("restarts %d, %+v, %+v", e.reboots.Load(), st.Update, st.LastApply)
	}
}

func TestAPersonCanTryTheFailedVersionAgain(t *testing.T) {
	e := broken(t)
	e.nights(1)
	e.onReboot = e.fb.Boot
	if err := e.apply(); err != nil {
		t.Fatal(err)
	}
	e.restart()
	if e.fb.Booted() != v2.Digest || len(e.a.st.Failed) != 0 {
		t.Fatalf("booted %s, failed %v", e.fb.Booted(), e.a.st.Failed)
	}
}

// Rolled back by hand: the night does not undo what the person did.
func TestARollbackByHandHolds(t *testing.T) {
	e := newEnv(t, ref)
	e.fb.Publish(ref, v2)
	e.nights(1)
	e.restart()
	if e.fb.Booted() != v2.Digest {
		t.Fatalf("setup: booted %s", e.fb.Booted())
	}
	if _, err := e.a.Rollback(true); err != nil {
		t.Fatal(err)
	}
	e.a.Wait()
	e.restart()
	if r := e.status().LastApply.Result; r != "rolled-back" {
		t.Fatalf("result %q: it did start", r)
	}
	e.nights(2)
	if e.fb.Booted() != v1.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
}

// Left by hand once, offered again (after another channel, for example), and
// then it does not start: a failure, not the button of last time (BUG-937).
func TestTheSameVersionFailsAfterARollbackByHand(t *testing.T) {
	e := broken(t)
	e.a.st.LeftByHand = v2.Digest
	e.nights(1)
	e.restart()
	if r := e.status().LastApply.Result; e.fb.Booted() != v1.Digest || r != "not-booted" {
		t.Fatalf("booted %s, result %q", e.fb.Booted(), r)
	}
}

// The power went away before the update was written: nothing failed, the
// next night tries again.
func TestAPowerCutIsNotAFailure(t *testing.T) {
	e := newEnv(t, ref)
	e.onReboot = e.fb.PowerCut
	e.fb.Publish(ref, v2)
	if err := e.apply(); err != nil {
		t.Fatal(err)
	}
	e.onReboot = e.fb.Boot
	e.restart()
	if st := e.status(); e.fb.Booted() != v1.Digest || len(e.a.st.Failed) != 0 || st.LastApply.Result != "not-booted" {
		t.Fatalf("booted %s, failed %v, %+v", e.fb.Booted(), e.a.st.Failed, st.LastApply)
	}
	e.nights(1)
	if e.fb.Booted() != v2.Digest {
		t.Fatalf("booted %s", e.fb.Booted())
	}
}
