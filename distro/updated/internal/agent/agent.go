// SPDX-License-Identifier: MPL-2.0

// Package agent is the core of alpha-updated: one operation at a time on top
// of bootc (check, download-only, apply, switch channel, rollback), persisted
// settings and state, and the maintenance-window scheduler that never reboots
// while the media server reports playback.
package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/DenisHumen/kinolune/distro/updated/internal/bootc"
	"github.com/DenisHumen/kinolune/distro/updated/internal/rollout"
	"github.com/DenisHumen/kinolune/distro/updated/internal/settings"
	"github.com/DenisHumen/kinolune/distro/updated/internal/varsnap"
)

// Bootc is the subset of bootc.Client the agent uses.
type Bootc interface {
	Status(ctx context.Context) (*bootc.Host, error)
	Check(ctx context.Context) error
	Download(ctx context.Context) error
	Unlock(ctx context.Context) error
	Switch(ctx context.Context, image string) error
	Rollback(ctx context.Context) error
}

// VarSnapshotter keeps snapshots of /var (varsnap.Manager on a device).
type VarSnapshotter interface {
	Prepare(ctx context.Context, p varsnap.Pending) (varsnap.Pending, error)
	Confirm(ctx context.Context) error
	State(ctx context.Context) (varsnap.State, error)
}

// Rebooter restarts the machine (systemctl reboot on a device).
type Rebooter interface {
	Reboot(ctx context.Context) error
}

// Errors the API maps to HTTP status codes.
var (
	ErrBusy       = errors.New("another operation is running")
	ErrNoUpdate   = errors.New("no update to apply")
	ErrNoRollback = errors.New("no previous deployment to roll back to")
	ErrInvalid    = errors.New("invalid request")
	// ErrHalted: the rollout of this update is stopped (DIST-012).
	ErrHalted = errors.New("the rollout of this update is halted")
)

// Codes of the failures that are told to the person in their language: the
// screens translate the code, the message stays for the log (BUG-380).
const (
	// CodeReplaced: another version (OpError.Version) is out instead of the
	// chosen one, choose again.
	CodeReplaced = "version-replaced"
	// CodeWithdrawn: the chosen version (OpError.Version) is not in the
	// registry any more.
	CodeWithdrawn = "version-withdrawn"
	// CodeOlder: the build of the channel (OpError.Version) is older than
	// the running one, so it is not an update (BUG-387).
	CodeOlder = "version-older"
	// CodeEmpty: nothing was published on the channel (OpError.Version is
	// its name) yet; the system stays on the one it was on (BUG-776).
	CodeEmpty = "channel-empty"
	// CodeOffline: the registry cannot be reached. CodeNoSpace: the system
	// disk is full. CodeSignature: the image does not carry our signature.
	CodeOffline   = "offline"
	CodeNoSpace   = "no-space"
	CodeSignature = "signature"
)

// versionError: the version the person agreed to is not the one that could
// be installed now, so nothing is.
type versionError struct{ code, version string }

func (e versionError) Error() string {
	switch e.code {
	case CodeWithdrawn:
		return "version " + e.version + " is no longer in the registry"
	case CodeOlder:
		return "version " + e.version + " of the channel is older than the running one"
	case CodeEmpty:
		return "nothing is published on the channel " + e.version + " yet"
	}
	return "the chosen version was replaced by " + e.version + ": choose again"
}

// Rollout decides whether this device installs an update now (DIST-012,
// rollout.Source). Nil: every update is installed as soon as it is found.
type Rollout interface {
	Decide(ctx context.Context, channel, digest string) rollout.Decision
}

// Update phases (Status.Update.State).
const (
	PhaseUpToDate       = "up-to-date"
	PhaseAvailable      = "available"
	PhaseDownloaded     = "downloaded"
	PhaseStaged         = "staged"
	PhaseRollbackQueued = "rollback-queued"
	PhaseUnknown        = "unknown"
)

// Operation kinds.
const (
	OpCheck    = "check"
	OpDownload = "download"
	OpApply    = "apply"
	OpSwitch   = "switch"
	OpRollback = "rollback"
)

// Config tunes the agent.
type Config struct {
	// DefaultAuto is the automatic mode until the user chooses one; empty: install.
	DefaultAuto settings.AutoMode
	// StateDir holds settings.json and state.json (/var/lib/alpha/updated).
	StateDir string
	// CheckInterval between automatic checks (default 6h).
	CheckInterval time.Duration
	// RetryAfter is the pause after a failed automatic operation (default 30m).
	RetryAfter time.Duration
	// DefaultRepo is used for a channel switch when the booted deployment has
	// no image reference (ALPHA_IMAGE_REPO from /usr/share/alpha/version).
	DefaultRepo string
	// OSVersion is shown in the status (ALPHA_OS_VERSION).
	OSVersion string
	Logger    *slog.Logger
	// VarSnap snapshots /var before an update (DIST-010); nil disables it.
	VarSnap VarSnapshotter
	// BootHealthy tells that the booted deployment passed its health checks
	// (boot-complete.target); the /var marker is dropped only then.
	BootHealthy func(ctx context.Context) bool
	// Rollout gates automatic updates by the signed channel manifest
	// (DIST-012); nil turns the staged rollout off.
	Rollout Rollout
	// Now is the clock (tests replace it).
	Now func() time.Time
}

// Operation is the running operation.
type Operation struct {
	Kind      string    `json:"kind"`
	StartedAt time.Time `json:"started_at"`
	// Auto is true when the scheduler started it.
	Auto bool `json:"auto"`
}

// OpError is the last failed operation.
type OpError struct {
	Op      string `json:"op"`
	Message string `json:"message"`
	// Code and Version: see CodeReplaced; empty for the words of bootc.
	Code    string    `json:"code,omitempty"`
	Version string    `json:"version,omitempty"`
	At      time.Time `json:"at"`
}

func (a *Agent) opError(op string, err error) *OpError {
	e := &OpError{Op: op, Message: err.Error(), At: a.cfg.Now()}
	var v versionError
	if errors.As(err, &v) {
		e.Code, e.Version = v.code, v.version
		return e
	}
	e.Code = knownCause(e.Message)
	return e
}

// knownCause names the causes a person can do something about; bootc and the
// registry client tell them only in English words. Empty: the words are shown.
func knownCause(message string) string {
	m := strings.ToLower(message)
	for _, c := range []struct {
		code  string
		words []string
	}{
		{CodeNoSpace, []string{"no space left on device", "disk quota exceeded"}},
		{CodeSignature, []string{"signature was required", "no signature exists", "invalid signature", "source image rejected"}},
		{CodeOffline, []string{"no such host", "dial tcp", "network is unreachable", "no route to host", "connection refused", "connection reset", "i/o timeout", "tls handshake timeout", "temporary failure in name resolution"}},
	} {
		if slices.ContainsFunc(c.words, func(w string) bool { return strings.Contains(m, w) }) {
			return c.code
		}
	}
	return ""
}

// ApplyRecord remembers the last applied update across the reboot.
type ApplyRecord struct {
	Digest  string    `json:"digest"`
	Version string    `json:"version,omitempty"`
	At      time.Time `json:"at"`
	// From is the digest that ran before.
	From string `json:"from,omitempty"`
	// Result: "pending" (rebooting), "booted" or "not-booted" (the old
	// deployment came back: greenboot rollback or a manual choice).
	Result string `json:"result"`
	// VarSnapshot is the /var snapshot taken right before the reboot.
	VarSnapshot string `json:"var_snapshot,omitempty"`
}

// state is persisted in state.json.
type state struct {
	LastCheck   time.Time `json:"last_check,omitzero"`
	LastAttempt time.Time `json:"last_attempt,omitzero"`
	// PendingApply: the user asked to apply in the next maintenance window.
	PendingApply bool `json:"pending_apply"`
	// PendingDigest is the version that request was made for: another one
	// is not installed in its name (BUG-380).
	PendingDigest string `json:"pending_digest,omitempty"`
	// Halted is the digest whose rollout was last seen stopped. A version
	// that waits here and was halted gives way to a newer one.
	Halted string `json:"halted,omitempty"`
	// Failed are the digests that were installed here and left again, by the
	// health checks or by a person. The agent does not install them by
	// itself; a person can (BUG-392).
	Failed []string `json:"failed,omitempty"`
	// OlderAsked is the build a person chose although it is older than the
	// running one (BUG-387).
	OlderAsked string `json:"older_asked,omitempty"`
	// Downloaded is the digest staged with --download-only and not yet
	// unlocked (for bootc versions that do not report downloadOnly).
	Downloaded string `json:"downloaded,omitempty"`
	// LeftByHand is the version somebody left with the rollback button.
	LeftByHand string       `json:"left_by_hand,omitempty"`
	LastApply  *ApplyRecord `json:"last_apply,omitempty"`
	LastError  *OpError     `json:"last_error,omitempty"`
}

// Agent is safe for concurrent use.
type Agent struct {
	cfg    Config
	bootc  Bootc
	veto   Vetoer
	reboot Rebooter
	log    *slog.Logger
	store  settings.Store

	mu           sync.Mutex
	settings     settings.Settings
	haveSettings bool // settings.json exists
	st           state
	op           *Operation
	host         *bootc.Host
	hostErr      error
	failedAt     map[string]time.Time
	// gone: a check found this digest, but the registry no longer serves it
	// (the tag moved back). bootc keeps naming it; the next check asks again.
	gone string
	// undelivered: this newer digest could not be downloaded; what is
	// downloaded already is offered meanwhile.
	undelivered  string
	lastPostpone time.Time
	varState     *varsnap.State
	varErr       error
	// lastRollout: the last rollout decision, for the status and the log.
	lastRollout *rollout.Decision
	ctx         context.Context
	wg          sync.WaitGroup
}

// New loads settings and state from cfg.StateDir.
func New(cfg Config, b Bootc, v Vetoer, r Rebooter) *Agent {
	if cfg.CheckInterval <= 0 {
		cfg.CheckInterval = 6 * time.Hour
	}
	if cfg.RetryAfter <= 0 {
		cfg.RetryAfter = 30 * time.Minute
	}
	if cfg.Logger == nil {
		cfg.Logger = slog.New(slog.DiscardHandler)
	}
	if cfg.Now == nil {
		cfg.Now = settings.Now
	}
	if v == nil {
		v = NoVeto{}
	}
	a := &Agent{
		cfg: cfg, bootc: b, veto: v, reboot: r, log: cfg.Logger,
		store:    settings.Store{Path: filepath.Join(cfg.StateDir, "settings.json"), Auto: cfg.DefaultAuto},
		failedAt: map[string]time.Time{},
		ctx:      context.Background(),
	}
	s, err := a.store.Load()
	if err != nil {
		a.log.Warn("settings unreadable, using defaults", "err", err)
	}
	a.settings = s
	if _, err := os.Stat(a.store.Path); err == nil {
		a.haveSettings = true
	}
	if data, err := os.ReadFile(a.statePath()); err == nil {
		if err := json.Unmarshal(data, &a.st); err != nil {
			a.log.Warn("state unreadable, starting fresh", "err", err)
			a.st = state{}
		}
	}
	return a
}

func (a *Agent) statePath() string { return filepath.Join(a.cfg.StateDir, "state.json") }

// saveState writes state.json; the caller holds a.mu.
func (a *Agent) saveState() {
	if err := settings.WriteJSONAtomic(a.statePath(), a.st); err != nil {
		a.log.Error("cannot save state", "err", err)
	}
}

// Start sets the context for background operations and reconciles the last
// applied update with what actually booted.
func (a *Agent) Start(ctx context.Context) {
	a.mu.Lock()
	a.ctx = ctx
	a.mu.Unlock()
	a.loadVar(ctx)
	if vs := a.varStateCopy(); vs != nil && vs.LastRestore != nil {
		a.log.Info("last /var restore", "snapshot", vs.LastRestore.Snapshot,
			"at", vs.LastRestore.At, "update_that_did_not_hold", vs.LastRestore.Version)
	}
	h := a.refresh(ctx)
	a.mu.Lock()
	defer a.mu.Unlock()
	if h == nil {
		return
	}
	booted := h.Status.Booted.Digest()
	if !a.haveSettings && h.Spec.Image != nil {
		// A fresh device follows the channel it was installed from.
		if tag := bootc.Tag(h.Spec.Image.Image); validChannel(tag) {
			a.settings.Channel = tag
		}
	}
	a.reconcile(h, booted)
	if a.st.Downloaded != "" && h.Status.Staged.Digest() != a.st.Downloaded {
		a.st.Downloaded = "" // the staged download is gone (applied or discarded)
		a.saveState()
	}
}

// maxFailed bounds the list of versions that did not hold.
const maxFailed = 10

// reconcile compares the last applied update with what runs. Caller holds a.mu.
func (a *Agent) reconcile(h *bootc.Host, booted string) {
	before := a.st.OlderAsked
	if a.st.OlderAsked == booted {
		a.st.OlderAsked = ""
	}
	failed := len(a.st.Failed)
	a.st.Failed = slices.DeleteFunc(a.st.Failed, func(d string) bool { return d == booted })
	changed := before != a.st.OlderAsked || failed != len(a.st.Failed)
	la := a.st.LastApply
	switch {
	case la == nil:
	case booted == la.Digest:
		if la.Result == "pending" {
			la.Result = "booted"
			changed = true
			a.log.Info("update booted", "digest", la.Digest, "version", la.Version)
		}
	case a.cameBack(h, la, booted):
		// It started here and the machine is back on the version before it.
		a.log.Warn("the update did not hold, it is not installed again by itself",
			"digest", la.Digest, "version", la.Version, "booted", booted)
		la.Result = "not-booted"
		if a.st.LeftByHand == la.Digest {
			la.Result = "rolled-back" // it worked, somebody asked for the one before (BUG-893)
		}
		a.st.Failed = append(a.st.Failed, la.Digest)
		if n := len(a.st.Failed); n > maxFailed {
			a.st.Failed = a.st.Failed[n-maxFailed:]
		}
		changed = true
	case la.Result == "pending":
		// Never written, e.g. the power went away: it may be tried again.
		la.Result = "not-booted"
		changed = true
		a.log.Warn("applied update did not boot, running the previous deployment",
			"wanted", la.Digest, "booted", booted)
	}
	if changed {
		a.saveState()
	}
}

// cameBack: the version la installed is behind the running one, which is the
// one it was installed from; or /var was put back to its snapshot.
func (a *Agent) cameBack(h *bootc.Host, la *ApplyRecord, booted string) bool {
	if la.From == "" || la.From != booted {
		return false
	}
	if h.Status.Rollback.Digest() == la.Digest {
		return true
	}
	vs := a.varState
	return la.VarSnapshot != "" && vs != nil && vs.LastRestore != nil && vs.LastRestore.Snapshot == la.VarSnapshot
}

// loadVar reads the /var snapshot state.
func (a *Agent) loadVar(ctx context.Context) {
	if a.cfg.VarSnap == nil {
		return
	}
	st, err := a.cfg.VarSnap.State(ctx)
	a.mu.Lock()
	defer a.mu.Unlock()
	if err != nil {
		a.varState, a.varErr = nil, err
		if !errors.Is(err, varsnap.ErrNoLayout) {
			a.log.Warn("cannot read /var snapshots", "err", err)
		}
		return
	}
	a.varState, a.varErr = &st, nil
}

func (a *Agent) varStateCopy() *varsnap.State {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.varState == nil {
		return nil
	}
	st := *a.varState
	return &st
}

// confirmVar drops the /var marker once the update booted and is healthy.
func (a *Agent) confirmVar(ctx context.Context, h *bootc.Host) {
	vs := a.varStateCopy()
	if vs == nil || vs.Pending == nil || h == nil {
		return
	}
	if cs := h.Status.Booted.Checksum(); cs == "" || cs != vs.Pending.ToChecksum {
		return
	}
	if a.cfg.BootHealthy == nil || !a.cfg.BootHealthy(ctx) {
		return
	}
	if err := a.cfg.VarSnap.Confirm(ctx); err != nil {
		a.log.Warn("cannot drop the /var snapshot marker", "err", err)
		return
	}
	a.log.Info("update is healthy, /var is kept", "version", vs.Pending.ToVersion, "snapshot", vs.Pending.Snapshot)
	a.loadVar(ctx)
}

// snapshotVar takes the /var snapshot right before rebooting into staged.
func (a *Agent) snapshotVar(ctx context.Context, h *bootc.Host) (string, error) {
	if a.cfg.VarSnap == nil {
		return "", nil
	}
	b, s := h.Status.Booted, h.Status.Staged
	if b.Checksum() == "" || s.Checksum() == "" {
		a.log.Warn("bootc status has no ostree checksums, /var snapshot skipped")
		return "", nil
	}
	p := varsnap.Pending{FromChecksum: b.Checksum(), ToChecksum: s.Checksum(), ToDigest: s.Digest()}
	if b.Image != nil {
		p.FromVersion = b.Image.Version
	}
	if s.Image != nil {
		p.ToVersion = s.Image.Version
	}
	p, err := a.cfg.VarSnap.Prepare(ctx, p)
	if errors.Is(err, varsnap.ErrNoLayout) {
		a.log.Warn("no @var subvolume, update without a /var snapshot", "err", err)
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("snapshot of /var before the update: %w", err)
	}
	a.loadVar(ctx)
	return p.Snapshot, nil
}

func validChannel(c string) bool {
	for _, x := range settings.Channels {
		if c == x {
			return true
		}
	}
	return false
}

// Wait blocks until background operations finish (tests, shutdown).
func (a *Agent) Wait() { a.wg.Wait() }

// refresh reads bootc status and caches it; returns nil on error.
func (a *Agent) refresh(ctx context.Context) *bootc.Host {
	h, err := a.bootc.Status(ctx)
	a.mu.Lock()
	defer a.mu.Unlock()
	if err != nil {
		a.hostErr = err
		a.log.Error("bootc status failed", "err", err)
		return nil
	}
	a.host, a.hostErr = h, nil
	return h
}

// newer returns the version to download: nil when there is none, or when the
// staged one stays because it is already on its way. Caller holds a.mu.
func (a *Agent) newer(h *bootc.Host) *bootc.ImageStatus {
	av := h.Available()
	if av == nil || av.ImageDigest == a.gone || a.refusedOlder(h, av) {
		return nil
	}
	s := h.Status.Staged
	if s == nil || s.Digest() == a.st.Halted || (a.locked(s) && a.refusedOlder(h, s.Image)) {
		return av
	}
	// Unlocked: the next restart installs it. Asked for in the window: the
	// person chose this version, a newer one comes after it.
	if !a.locked(s) || (a.st.PendingApply && a.st.PendingDigest == s.Digest()) {
		return nil
	}
	return av
}

// offered returns the version the status shows and an apply installs.
// Caller holds a.mu.
func (a *Agent) offered(h *bootc.Host) *bootc.ImageStatus {
	s := h.Status.Staged
	if av := a.newer(h); av != nil {
		asked := a.st.PendingApply && a.st.PendingDigest == av.ImageDigest
		if s == nil || asked || av.ImageDigest != a.undelivered {
			return av
		}
	}
	if s == nil || (a.locked(s) && a.refusedOlder(h, s.Image)) {
		return nil
	}
	return s.Image
}

// older: img was built before the running image. A channel tag can point back
// in time: moved by hand, or left behind while the installer went on.
func older(h *bootc.Host, img *bootc.ImageStatus) bool {
	was, ok := bootedBuilt(h)
	is, ok2 := img.Built()
	return ok && ok2 && is.Before(was)
}

func bootedBuilt(h *bootc.Host) (time.Time, bool) {
	if h.Status.Booted == nil {
		return time.Time{}, false
	}
	return h.Status.Booted.Image.Built()
}

// refusedOlder: older, and nobody asked for it. Caller holds a.mu.
func (a *Agent) refusedOlder(h *bootc.Host, img *bootc.ImageStatus) bool {
	return older(h, img) && img.ImageDigest != a.st.OlderAsked
}

// byItself tells whether the agent may install img without a person asking
// for it: only a build that is known not to be older than the running one
// and that did not fail here before. Caller holds a.mu.
func (a *Agent) byItself(h *bootc.Host, img *bootc.ImageStatus) bool {
	if img == nil || slices.Contains(a.st.Failed, img.ImageDigest) {
		return false
	}
	was, ok := bootedBuilt(h)
	is, ok2 := img.Built()
	return ok && ok2 && !is.Before(was)
}

// olderInChannel is the build of the channel when it is older than the
// running one, for the status. Caller holds a.mu.
func (a *Agent) olderInChannel(h *bootc.Host) *bootc.ImageStatus {
	if av := h.Available(); av != nil && older(h, av) {
		return av
	}
	if s := h.Status.Staged; s != nil && older(h, s.Image) {
		return s.Image
	}
	return nil
}

// locked: downloaded, and a restart does not install it. Caller holds a.mu.
func (a *Agent) locked(s *bootc.BootEntry) bool {
	return s.DownloadOnly || (a.st.Downloaded != "" && a.st.Downloaded == s.Digest())
}

// phase computes the update phase; caller holds a.mu.
func (a *Agent) phase(h *bootc.Host) string {
	if h == nil {
		return PhaseUnknown
	}
	if h.Status.RollbackQueued {
		return PhaseRollbackQueued
	}
	s, off := h.Status.Staged, a.offered(h)
	switch {
	case off != nil && off.ImageDigest != s.Digest():
		return PhaseAvailable
	case s == nil || off == nil:
		return PhaseUpToDate
	case a.locked(s):
		return PhaseDownloaded
	}
	return PhaseStaged
}

// begin marks kind as running; false if something else runs. Holds a.mu.
func (a *Agent) begin(kind string, auto bool) bool {
	if a.op != nil {
		return false
	}
	a.op = &Operation{Kind: kind, StartedAt: a.cfg.Now(), Auto: auto}
	return true
}

// finish clears the running operation and records the result.
func (a *Agent) finish(kind string, auto bool, started time.Time, err error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.op = nil
	dur := a.cfg.Now().Sub(started)
	if err != nil {
		a.st.LastError = a.opError(kind, err)
		if auto {
			a.failedAt[kind] = a.cfg.Now()
		}
		a.log.Error("operation failed", "op", kind, "auto", auto, "duration", dur, "err", err)
	} else {
		if a.st.LastError != nil && a.st.LastError.Op == kind {
			a.st.LastError = nil
		}
		delete(a.failedAt, kind)
		a.log.Info("operation done", "op", kind, "auto", auto, "duration", dur)
	}
	a.saveState()
}

// run executes fn as operation kind, synchronously.
func (a *Agent) run(ctx context.Context, kind string, auto bool, fn func(context.Context) error) error {
	a.mu.Lock()
	if !a.begin(kind, auto) {
		a.mu.Unlock()
		return ErrBusy
	}
	started := a.op.StartedAt
	a.mu.Unlock()
	a.log.Info("operation started", "op", kind, "auto", auto)
	err := fn(ctx)
	a.refresh(ctx)
	a.finish(kind, auto, started, err)
	return err
}

// async starts fn as operation kind in the background.
func (a *Agent) async(kind string, fn func(context.Context) error) (Operation, error) {
	a.mu.Lock()
	if !a.begin(kind, false) {
		op := *a.op
		a.mu.Unlock()
		return op, ErrBusy
	}
	op := *a.op
	ctx := a.ctx
	a.wg.Add(1)
	a.mu.Unlock()
	a.log.Info("operation started", "op", kind, "auto", false)
	go func() {
		defer a.wg.Done()
		err := fn(ctx)
		a.refresh(ctx)
		a.finish(kind, false, op.StartedAt, err)
	}()
	return op, nil
}

// --- operations -------------------------------------------------------

func (a *Agent) doCheck(ctx context.Context) error {
	a.mu.Lock()
	a.st.LastAttempt = a.cfg.Now()
	a.mu.Unlock()
	if err := a.bootc.Check(ctx); err != nil {
		return err
	}
	a.mu.Lock()
	a.st.LastCheck = a.cfg.Now()
	a.gone, a.undelivered = "", ""
	a.mu.Unlock()
	if h, err := a.bootc.Status(ctx); err == nil {
		if av := h.Available(); av != nil && older(h, av) {
			a.log.Warn("the channel holds an older build, staying on this one", "channel_version", av.Version,
				"digest", av.ImageDigest, "built", av.Timestamp)
		} else if av != nil {
			a.log.Info("update available", "version", av.Version, "digest", av.ImageDigest)
		} else {
			a.log.Info("no update available")
		}
	}
	return nil
}

func (a *Agent) doDownload(ctx context.Context) error {
	h, err := a.bootc.Status(ctx)
	if err != nil {
		return err
	}
	want := a.lockedNewer(h)
	if want == nil && h.Status.Staged != nil {
		return nil // already downloaded or staged, nothing newer to take its place
	}
	if want == nil {
		if err := a.doCheck(ctx); err != nil {
			return err
		}
		if h, err = a.bootc.Status(ctx); err != nil {
			return err
		}
		if want = a.lockedNewer(h); want == nil {
			return ErrNoUpdate
		}
	}
	_, err = a.fetch(ctx, h, want)
	return err
}

// fetch downloads want, the version newer than h has, behind the lock: no
// restart installs anything until Unlock. It returns what waits now, which
// is another version when the tag has moved meanwhile, and the old one (or
// nil) when the registry took want back.
func (a *Agent) fetch(ctx context.Context, h *bootc.Host, want *bootc.ImageStatus) (*bootc.BootEntry, error) {
	old := h.Status.Staged.Digest()
	if err := a.bootc.Download(ctx); err != nil {
		a.mu.Lock()
		a.undelivered = want.ImageDigest
		a.mu.Unlock()
		return nil, err
	}
	h, err := a.bootc.Status(ctx)
	if err != nil {
		return nil, err
	}
	got := h.Status.Staged.Digest()
	a.mu.Lock()
	a.st.Downloaded = got
	a.undelivered = ""
	if got == old {
		a.gone = want.ImageDigest
	}
	refused := h.Status.Staged != nil && a.refusedOlder(h, h.Status.Staged.Image)
	a.mu.Unlock()
	if refused {
		// The tag moved back between the check and the download. It is
		// locked: a restart does not install it.
		return nil, versionError{CodeOlder, h.Status.Staged.Image.Version}
	}
	if got == old {
		a.log.Warn("the registry no longer has this version", "digest", want.ImageDigest, "staged", got)
	} else {
		a.log.Info("update downloaded", "digest", got, "instead_of", old)
	}
	return h.Status.Staged, nil
}

// lockedNewer is newer for callers that do not hold a.mu.
func (a *Agent) lockedNewer(h *bootc.Host) *bootc.ImageStatus {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.newer(h)
}

// doApply makes the update the next boot and reboots.
func (a *Agent) doApply(ctx context.Context, auto bool) error {
	h, err := a.bootc.Status(ctx)
	if err != nil {
		return err
	}
	a.mu.Lock()
	ph := a.phase(h)
	a.mu.Unlock()
	switch ph {
	case PhaseDownloaded, PhaseStaged:
		// It is here. A downloaded one stays locked until the snapshot is made.
	case PhaseAvailable, PhaseUpToDate:
		if ph == PhaseUpToDate {
			if err := a.doCheck(ctx); err != nil {
				return err
			}
			if h, err = a.bootc.Status(ctx); err != nil {
				return err
			}
		}
		want := a.lockedNewer(h)
		if want == nil {
			a.mu.Lock()
			old := a.olderInChannel(h)
			a.mu.Unlock()
			if old != nil {
				return versionError{CodeOlder, old.Version}
			}
			return ErrNoUpdate
		}
		// Not a plain `bootc upgrade`: when the registry has nothing newer
		// than the version that waits here, that unlocks it, and the next
		// restart installs what nobody agreed to.
		got, err := a.fetch(ctx, h, want)
		if err != nil {
			if !auto && h.Status.Staged != nil {
				a.forgetWindow(want.ImageDigest)
			}
			return err
		}
		switch got.Digest() {
		case want.ImageDigest:
		case h.Status.Staged.Digest():
			return versionError{CodeWithdrawn, want.Version}
		default:
			return versionError{CodeReplaced, got.Image.Version}
		}
	default:
		return fmt.Errorf("%w: update state is %s", ErrInvalid, ph)
	}
	h, err = a.bootc.Status(ctx)
	if err != nil {
		return err
	}
	if h.Status.Staged == nil {
		return errors.New("bootc did not stage a deployment")
	}
	if auto {
		// Last look right before the reboot: playback may have started while
		// we were downloading.
		if busy, reason := a.vetoed(ctx); busy {
			a.log.Info("reboot postponed: the machine is in use", "reason", reason)
			return nil // the next tick in the window tries again
		}
	}
	rec := &ApplyRecord{Digest: h.Status.Staged.Digest(), From: h.Status.Booted.Digest(), At: a.cfg.Now(), Result: "pending"}
	if h.Status.Staged.Image != nil {
		rec.Version = h.Status.Staged.Image.Version
	}
	// Written before the snapshot, so that it is in it. When the update does
	// not hold, /var goes back to that snapshot and state.json with it: a
	// note made later would be gone, and the same version, or a request «in
	// the window», would be installed again and again (BUG-392).
	a.mu.Lock()
	before := a.st
	locked := a.locked(h.Status.Staged)
	a.st.PendingApply, a.st.PendingDigest = false, ""
	a.st.Downloaded = ""
	a.st.LastApply = rec
	a.st.LeftByHand = "" // from here on a way back is not the button of last time (BUG-937)
	a.saveState()
	a.mu.Unlock()
	restore := func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.st.PendingApply, a.st.PendingDigest = before.PendingApply, before.PendingDigest
		a.st.Downloaded, a.st.LastApply = before.Downloaded, before.LastApply
		a.st.LeftByHand = before.LeftByHand
		a.saveState()
	}
	snap, err := a.snapshotVar(ctx, h)
	if err != nil {
		restore()
		return err // nothing reboots without the snapshot
	}
	a.mu.Lock()
	rec.VarSnapshot = snap
	a.saveState()
	a.mu.Unlock()
	// Last of all: an unlocked version is installed by any restart, also by
	// one that somebody asks for while the snapshot is not there (BUG-892).
	if locked {
		if err := a.bootc.Unlock(ctx); err != nil {
			if snap != "" {
				// This boot is not a try of the new version.
				if err := a.cfg.VarSnap.Confirm(ctx); err != nil {
					a.log.Warn("the mark of the update stays", "err", err)
				}
			}
			restore()
			return err
		}
	}
	a.log.Info("rebooting into the update", "digest", rec.Digest, "version", rec.Version, "auto", auto)
	return a.reboot.Reboot(ctx)
}

// forgetWindow: «install now» was pressed for the version asked for in the
// window and it could not be downloaded. The press took the place of that
// request, so the version that is here already can be offered.
func (a *Agent) forgetWindow(digest string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.st.PendingDigest == digest {
		a.st.PendingApply, a.st.PendingDigest = false, ""
	}
}

// --- public API ---------------------------------------------------------

// Check starts `bootc upgrade --check` in the background.
func (a *Agent) Check() (Operation, error) {
	return a.async(OpCheck, a.doCheck)
}

// Download starts `bootc upgrade --download-only` in the background.
func (a *Agent) Download() (Operation, error) {
	return a.async(OpDownload, a.doDownload)
}

// Apply: when "now" applies and reboots at once (an explicit user action is
// not vetoed); when "maintenance" marks the update for the next window.
func (a *Agent) Apply(when string) (*Operation, error) {
	switch when {
	case "", "now":
		if a.halted() {
			return nil, ErrHalted
		}
		op, err := a.async(OpApply, func(ctx context.Context) error { return a.doApply(ctx, false) })
		return &op, err
	case "maintenance":
		a.mu.Lock()
		a.st.PendingApply, a.st.PendingDigest = true, ""
		if a.host != nil {
			if off := a.offered(a.host); off != nil {
				a.st.PendingDigest = off.ImageDigest
			}
		}
		a.saveState()
		a.mu.Unlock()
		a.log.Info("update will be applied in the maintenance window")
		return nil, nil
	default:
		return nil, fmt.Errorf("%w: when must be \"now\" or \"maintenance\"", ErrInvalid)
	}
}

// AllowOlder records that a person wants the build of the channel although it
// is older than the running one. Without such a build it changes nothing.
func (a *Agent) AllowOlder() error {
	h := a.refresh(a.ctx)
	if h == nil {
		return ErrNoUpdate
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	old := a.olderInChannel(h)
	if old == nil {
		return ErrNoUpdate
	}
	a.st.OlderAsked = old.ImageDigest
	a.saveState()
	a.log.Warn("a person asked for the older build of the channel", "version", old.Version, "digest", old.ImageDigest)
	return nil
}

// halted: the update an explicit apply would install has its rollout
// stopped. A failed status or manifest read does not stop the user.
func (a *Agent) halted() bool {
	if a.cfg.Rollout == nil {
		return false
	}
	h := a.refresh(a.ctx)
	if h == nil {
		return false
	}
	digest := ""
	a.mu.Lock()
	if off := a.offered(h); off != nil {
		digest = off.ImageDigest
	}
	channel := a.settings.Channel
	a.mu.Unlock()
	return digest != "" && !a.released(a.ctx, channel, digest, true)
}

// CancelPending drops a "maintenance" apply request.
func (a *Agent) CancelPending() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.st.PendingApply, a.st.PendingDigest = false, ""
	a.saveState()
}

// bindPending keeps «install in the window» about the version it was made
// for. When that version can no longer be installed (a newer one took its
// place before the download, or it was halted and a newer one is out), the
// request is dropped and the person is told: another version is not
// installed in its name. Caller holds a.mu.
func (a *Agent) bindPending(h *bootc.Host) {
	off := a.offered(h)
	if !a.st.PendingApply || off == nil || off.ImageDigest == a.st.PendingDigest {
		return
	}
	if a.st.PendingDigest == "" {
		a.st.PendingDigest = off.ImageDigest // asked before a check, or by an older agent
		a.saveState()
		return
	}
	asked := a.st.PendingDigest
	a.log.Warn("the version asked for in the window was replaced, the request is dropped",
		"asked", asked, "now", off.ImageDigest, "version", off.Version)
	a.st.PendingApply, a.st.PendingDigest = false, ""
	why := versionError{CodeReplaced, off.Version}
	if av := h.Available(); av != nil && av.ImageDigest == asked && asked == a.gone {
		why = versionError{CodeWithdrawn, av.Version}
	}
	a.st.LastError = a.opError(OpApply, why)
	a.saveState()
}

// Rollback queues the previous deployment for the next boot and, if reboot
// is true, reboots into it.
func (a *Agent) Rollback(reboot bool) (Operation, error) {
	return a.async(OpRollback, func(ctx context.Context) error {
		h, err := a.bootc.Status(ctx)
		if err != nil {
			return err
		}
		if !h.Status.RollbackQueued {
			if h.Status.Rollback == nil {
				return ErrNoRollback
			}
			if err := a.bootc.Rollback(ctx); err != nil {
				return err
			}
			a.log.Info("rollback queued", "to", h.Status.Rollback.Digest())
		}
		a.mu.Lock()
		a.st.PendingApply, a.st.PendingDigest = false, ""
		a.st.Downloaded = ""
		a.st.LeftByHand = h.Status.Booted.Digest()
		a.saveState()
		a.mu.Unlock()
		if reboot {
			a.log.Info("rebooting into the previous deployment")
			return a.reboot.Reboot(ctx)
		}
		return nil
	})
}

// Settings returns the current settings.
func (a *Agent) Settings() settings.Settings {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.settings
}

// SetSettings validates and stores a patch. A channel change starts
// `bootc switch <repo>:<channel>` in the background (returned operation).
func (a *Agent) SetSettings(p settings.Patch) (settings.Settings, *Operation, error) {
	a.mu.Lock()
	next := a.settings.Apply(p)
	if err := next.Validate(); err != nil {
		a.mu.Unlock()
		return a.settings, nil, fmt.Errorf("%w: %v", ErrInvalid, err)
	}
	var target string
	if h := a.host; h != nil && p.Channel != nil {
		repo := a.cfg.DefaultRepo
		cur := ""
		if h.Spec.Image != nil && h.Spec.Image.Image != "" {
			repo = bootc.Repository(h.Spec.Image.Image)
			cur = h.Spec.Image.Image
		}
		if want := repo + ":" + next.Channel; repo != "" && want != cur {
			target = want
		}
	}
	if target != "" && a.op != nil {
		a.mu.Unlock()
		return a.settings, nil, ErrBusy
	}
	prev := a.settings
	if err := a.store.Save(next); err != nil {
		a.mu.Unlock()
		return prev, nil, err
	}
	a.settings, a.haveSettings = next, true
	a.mu.Unlock()
	a.log.Info("settings changed", "channel", next.Channel, "auto", next.Auto, "window", next.Window)
	if target == "" {
		return next, nil, nil
	}
	op, err := a.async(OpSwitch, func(ctx context.Context) error {
		a.log.Info("switching channel", "image", target)
		if err := a.bootc.Switch(ctx, target); err != nil {
			a.backToChannel(next.Channel, prev.Channel)
			if bootc.NoSuchImage(err) {
				return versionError{CodeEmpty, next.Channel}
			}
			return err
		}
		a.mu.Lock()
		a.st.Downloaded = ""
		a.st.PendingDigest = "" // «in the window» now means the new channel
		a.mu.Unlock()
		return nil
	})
	if err != nil {
		return next, nil, err
	}
	return next, &op, nil
}

// backToChannel takes back the choice of a channel the system could not go
// to: what the settings say is what the system follows (BUG-776).
func (a *Agent) backToChannel(from, to string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.settings.Channel != from {
		return // changed again meanwhile
	}
	next := a.settings
	next.Channel = to
	if err := a.store.Save(next); err != nil {
		a.log.Warn("the channel in the settings could not be set back", "err", err)
		return
	}
	a.settings = next
}

// --- scheduler ------------------------------------------------------------

// Tick runs one scheduler step at time now: periodic check, background
// download, apply in the maintenance window. Operations run synchronously;
// call it from one goroutine (Run).
func (a *Agent) Tick(ctx context.Context, now time.Time) {
	a.mu.Lock()
	if a.op != nil {
		a.mu.Unlock()
		return
	}
	s, st := a.settings, a.st
	a.mu.Unlock()

	retry := func(kind string) bool {
		a.mu.Lock()
		defer a.mu.Unlock()
		at, failed := a.failedAt[kind]
		return !failed || now.Sub(at) >= a.cfg.RetryAfter
	}

	if now.Sub(st.LastCheck) >= a.cfg.CheckInterval && now.Sub(st.LastAttempt) >= a.cfg.RetryAfter {
		_ = a.run(ctx, OpCheck, true, a.doCheck)
	}

	h := a.refresh(ctx)
	if h == nil {
		return
	}
	a.confirmVar(ctx, h)
	a.mu.Lock()
	a.bindPending(h)
	next := a.newer(h)
	pending := a.st.PendingApply
	itself := a.byItself(h, next)
	a.mu.Unlock()

	// Also with an older version downloaded: the newer one takes its place.
	if next != nil && !h.Status.RollbackQueued && ((s.Auto != settings.AutoOff && itself) || pending) && retry(OpDownload) &&
		a.released(ctx, s.Channel, next.ImageDigest, pending) {
		if err := a.run(ctx, OpDownload, true, a.doDownload); err != nil {
			return
		}
		if h = a.refresh(ctx); h == nil {
			return
		}
	}

	// The decision above may have stopped the version that waits, and the
	// download may have brought another one than was asked for.
	a.mu.Lock()
	a.bindPending(h)
	ph := a.phase(h)
	pending = a.st.PendingApply
	itself = h.Status.Staged != nil && a.byItself(h, h.Status.Staged.Image)
	a.mu.Unlock()

	if !((s.Auto == settings.AutoInstall && itself) || pending) {
		return
	}
	if ph != PhaseDownloaded && ph != PhaseStaged {
		return
	}
	// The manifest may have halted it since the download; a downloaded
	// update also waits for its share. A staged one was let through before
	// (or the user staged it): only a halt stops it.
	if h.Status.Staged != nil &&
		!a.released(ctx, s.Channel, h.Status.Staged.Digest(), pending || ph == PhaseStaged) {
		return
	}
	w, err := settings.ParseWindow(s.Window)
	if err != nil || !w.Contains(now) {
		return
	}
	if busy, reason := a.vetoed(ctx); busy {
		a.mu.Lock()
		logIt := now.Sub(a.lastPostpone) >= 15*time.Minute
		if logIt {
			a.lastPostpone = now
		}
		a.mu.Unlock()
		if logIt {
			a.log.Info("update postponed: the machine is in use", "reason", reason)
		}
		return
	}
	if !retry(OpApply) {
		return
	}
	_ = a.run(ctx, OpApply, true, func(ctx context.Context) error { return a.doApply(ctx, true) })
}

// released asks the rollout whether the update with digest is for this
// device now. byUser (the user asked for it): only a halt says no.
func (a *Agent) released(ctx context.Context, channel, digest string, byUser bool) bool {
	if a.cfg.Rollout == nil || digest == "" {
		return true
	}
	d := a.cfg.Rollout.Decide(ctx, channel, digest)
	a.mu.Lock()
	prev := a.lastRollout
	a.lastRollout = &d
	switch {
	case d.Digest == "":
	case d.Reason == rollout.ReasonHalted:
		a.st.Halted = d.Digest
	case a.st.Halted == d.Digest:
		a.st.Halted = "" // the same release goes on
	}
	a.mu.Unlock()
	ok := d.Allowed || (byUser && d.Reason != rollout.ReasonHalted)
	if prev == nil || prev.Reason != d.Reason || prev.Percent != d.Percent || prev.Allowed != d.Allowed {
		if ok {
			a.log.Info("update released for this device", "digest", digest, "cohort", d.Cohort, "percent", d.Percent, "by_user", byUser && !d.Allowed)
		} else {
			a.log.Info("update held by the rollout", "digest", digest, "reason", d.Reason,
				"cohort", d.Cohort, "percent", d.Percent, "note", d.Note, "err", d.Error)
		}
	}
	return ok
}

// vetoed asks the media server; an error counts as busy (never reboot blind).
func (a *Agent) vetoed(ctx context.Context) (bool, string) {
	busy, reason, err := a.veto.Busy(ctx)
	if err != nil {
		a.log.Warn("cannot ask the media server about playback, postponing", "err", err)
		return true, "media server did not answer: " + err.Error()
	}
	return busy, reason
}

// Run calls Tick every interval until ctx ends, after an initial delay.
func (a *Agent) Run(ctx context.Context, delay, every time.Duration) {
	t := time.NewTimer(delay)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			a.Tick(ctx, a.cfg.Now())
			t.Reset(every)
		}
	}
}

// --- status ---------------------------------------------------------------

// Deployment is the API view of a bootc deployment.
type Deployment struct {
	Image        string `json:"image,omitempty"`
	Version      string `json:"version,omitempty"`
	Digest       string `json:"digest"`
	Timestamp    string `json:"timestamp,omitempty"`
	DownloadOnly bool   `json:"download_only,omitempty"`
	Pinned       bool   `json:"pinned,omitempty"`
}

func imageDeployment(i *bootc.ImageStatus) *Deployment {
	if i == nil {
		return nil
	}
	return &Deployment{Image: i.Image.Image, Version: i.Version, Digest: i.ImageDigest, Timestamp: i.Timestamp}
}

func deployment(e *bootc.BootEntry) *Deployment {
	if e == nil || e.Image == nil {
		return nil
	}
	return &Deployment{
		Image: e.Image.Image.Image, Version: e.Image.Version, Digest: e.Image.ImageDigest,
		Timestamp: e.Image.Timestamp, DownloadOnly: e.DownloadOnly, Pinned: e.Pinned,
	}
}

// UpdateInfo is GET /v1/update.
type UpdateInfo struct {
	State          string      `json:"state"`
	CurrentVersion string      `json:"current_version,omitempty"`
	Available      *Deployment `json:"available,omitempty"`
	// Failed: the offered version was installed here before and did not
	// hold. The agent leaves it alone, a person may try again (BUG-392).
	Failed bool `json:"failed,omitempty"`
	// Older is the build of the channel when it is older than the running
	// one. It is not an update and is not installed unless asked for with
	// {"older": true} (BUG-387).
	Older        *Deployment `json:"older,omitempty"`
	PendingApply bool        `json:"pending_apply"`
	LastCheck    *time.Time  `json:"last_check,omitempty"`
	Operation    *Operation  `json:"operation"`
	LastError    *OpError    `json:"last_error,omitempty"`
	// Rollout: the last decision of the staged rollout (DIST-012) about
	// the available update; absent when the rollout is off.
	Rollout *rollout.Decision `json:"rollout,omitempty"`
}

// Status is GET /v1/status.
type Status struct {
	OSVersion      string            `json:"os_version,omitempty"`
	Tracking       string            `json:"tracking,omitempty"`
	Booted         *Deployment       `json:"booted,omitempty"`
	Staged         *Deployment       `json:"staged,omitempty"`
	Rollback       *Deployment       `json:"rollback,omitempty"`
	RollbackQueued bool              `json:"rollback_queued"`
	Update         UpdateInfo        `json:"update"`
	LastApply      *ApplyRecord      `json:"last_apply,omitempty"`
	Settings       settings.Settings `json:"settings"`
	NextWindow     *time.Time        `json:"next_window,omitempty"`
	BootcError     string            `json:"bootc_error,omitempty"`
	// VarSnapshots: /var snapshots, the marker of an update being tried and
	// the last restore (DIST-010); absent without the @var layout.
	VarSnapshots *varsnap.State `json:"var_snapshots,omitempty"`
}

// Status refreshes bootc status unless an operation runs (then the cached
// one is shown, bootc may hold its lock).
func (a *Agent) Status(ctx context.Context) Status {
	a.mu.Lock()
	running := a.op != nil
	a.mu.Unlock()
	if !running {
		a.refresh(ctx)
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	h := a.host
	s := Status{OSVersion: a.cfg.OSVersion, Settings: a.settings, LastApply: a.st.LastApply}
	s.Update = UpdateInfo{State: a.phase(h), PendingApply: a.st.PendingApply, LastError: a.st.LastError}
	if a.lastRollout != nil && s.Update.State != PhaseUpToDate {
		d := *a.lastRollout
		s.Update.Rollout = &d
	}
	if a.op != nil {
		op := *a.op
		s.Update.Operation = &op
	}
	if !a.st.LastCheck.IsZero() {
		t := a.st.LastCheck
		s.Update.LastCheck = &t
	}
	if a.hostErr != nil {
		s.BootcError = a.hostErr.Error()
	}
	if a.varState != nil {
		vs := *a.varState
		s.VarSnapshots = &vs
	}
	if h != nil {
		if h.Spec.Image != nil {
			s.Tracking = h.Spec.Image.Image
		}
		s.Booted = deployment(h.Status.Booted)
		s.Staged = deployment(h.Status.Staged)
		s.Rollback = deployment(h.Status.Rollback)
		s.RollbackQueued = h.Status.RollbackQueued
		if s.Booted != nil {
			s.Update.CurrentVersion = s.Booted.Version
		}
		switch av := a.offered(h); {
		case av == nil:
		case av.ImageDigest == h.Status.Staged.Digest():
			s.Update.Available = s.Staged
		default:
			s.Update.Available = imageDeployment(av)
		}
		if av := s.Update.Available; av != nil {
			s.Update.Failed = slices.Contains(a.st.Failed, av.Digest)
		}
		s.Update.Older = imageDeployment(a.olderInChannel(h))
	}
	if w, err := settings.ParseWindow(a.settings.Window); err == nil &&
		(a.settings.Auto == settings.AutoInstall || a.st.PendingApply) {
		t := w.NextStart(a.cfg.Now())
		s.NextWindow = &t
	}
	return s
}
