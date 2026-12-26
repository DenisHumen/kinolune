// SPDX-License-Identifier: MPL-2.0

// Package fakebootc is an in-memory bootc for tests: it implements
// bootc.Runner, keeps booted/staged/rollback deployments and a registry, and
// answers `bootc status --format=json` in the real JSON shape.
package fakebootc

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"

	"github.com/DenisHumen/kinolune/distro/updated/internal/bootc"
)

// Image is one image in the fake registry.
type Image struct {
	Digest, Version string
	// Built is the build time; empty: DefaultBuilt, NoDate: the image does
	// not say.
	Built string
}

// DefaultBuilt is the build time of an Image that names none.
const DefaultBuilt = "2026-11-20T03:00:00Z"

// NoDate in Image.Built: bootc reports no timestamp.
const NoDate = "-"

func (i Image) timestamp() any {
	switch i.Built {
	case "":
		return DefaultBuilt
	case NoDate:
		return nil
	}
	return i.Built
}

type deployment struct {
	ref    string
	img    Image
	locked bool // --download-only and not yet --from-downloaded
}

// Fake is safe for concurrent use.
type Fake struct {
	mu sync.Mutex
	// Registry maps a full reference ("repo:tag") to the image it points to.
	Registry map[string]Image
	spec     string
	booted   *deployment
	staged   *deployment
	rollback *deployment
	queued   bool
	// pulled is the image each reference was last pulled to; cached holds,
	// by the digest of that image, what a check found after it. bootc keeps
	// it the same way: with an update staged, a newer one is recorded on the
	// staged image and the booted one still names the staged (BUG-380).
	pulled map[string]Image
	cached map[string]Image
	// OldBootc: do not report downloadOnly in status (bootc before the field).
	OldBootc bool
	// Fail makes a command fail: key is the args joined by spaces
	// ("upgrade --check"), value the stderr text.
	Fail map[string]string
	// Calls records every invocation.
	Calls []string
	// Block, if set, is waited on by mutating commands (tests of "busy").
	Block chan struct{}
}

// New returns a fake booted into ref with image img.
func New(ref string, img Image) *Fake {
	return &Fake{
		Registry: map[string]Image{ref: img},
		spec:     ref,
		booted:   &deployment{ref: ref, img: img},
		Fail:     map[string]string{},
		pulled:   map[string]Image{ref: img},
		cached:   map[string]Image{},
	}
}

// Publish points ref at a new image (a new release on the channel).
func (f *Fake) Publish(ref string, img Image) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.Registry[ref] = img
}

// SetFail makes a command fail ("" clears it).
func (f *Fake) SetFail(cmd, stderr string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if stderr == "" {
		delete(f.Fail, cmd)
	} else {
		f.Fail[cmd] = stderr
	}
}

// Boot simulates a reboot: a queued rollback wins, then an unlocked staged
// deployment; a locked (download-only) one stays staged.
func (f *Fake) Boot() {
	f.mu.Lock()
	defer f.mu.Unlock()
	switch {
	case f.queued:
		f.booted, f.rollback = f.rollback, f.booted
		f.queued = false
		f.spec = f.booted.ref
	case f.staged != nil && !f.staged.locked:
		f.rollback, f.booted, f.staged = f.booted, f.staged, nil
		f.spec = f.booted.ref
	}
	f.cached = map[string]Image{}
}

// GreenbootRollback simulates a new deployment that was started, failed its
// checks and was left by greenboot: the old one runs, the failed one stays
// behind it as the rollback, and what the last check found is still recorded.
func (f *Fake) GreenbootRollback() {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.staged != nil && !f.staged.locked {
		f.rollback = f.staged
	}
	f.staged = nil
}

// PowerCut simulates a power cut before the staged deployment was written:
// it is gone, everything else is as it was.
func (f *Fake) PowerCut() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.staged = nil
}

// look is what every contact with the registry does: a digest other than the
// last pulled one is recorded on that image. An unchanged one changes nothing,
// so an old record outlives the version it names.
func (f *Fake) look() Image {
	img := f.Registry[f.spec]
	if last := f.pulled[f.spec]; last.Digest != "" && last.Digest != img.Digest {
		f.cached[last.Digest] = img
	}
	return img
}

// pull is look and the download.
func (f *Fake) pull() Image {
	img := f.look()
	f.pulled[f.spec] = img
	return img
}

// Checksum is the ostree checksum the fake reports for a deployment of img.
func Checksum(img Image) string { return "cs-" + strings.TrimPrefix(img.Digest, "sha256:") }

// Booted returns the booted digest.
func (f *Fake) Booted() string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.booted.img.Digest
}

// CallList returns a copy of the calls.
func (f *Fake) CallList() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.Calls...)
}

// Run implements bootc.Runner.
func (f *Fake) Run(ctx context.Context, args ...string) ([]byte, error) {
	cmd := strings.Join(args, " ")
	f.mu.Lock()
	f.Calls = append(f.Calls, cmd)
	block := f.Block
	f.mu.Unlock()
	if block != nil && cmd != "status --format=json" {
		select {
		case <-block:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if msg, ok := f.Fail[cmd]; ok {
		return nil, &bootc.ExecError{Args: args, ExitCode: 1, Stderr: msg, Err: errors.New("exit status 1")}
	}
	switch {
	case cmd == "status --format=json":
		return f.status()
	case cmd == "upgrade --check":
		f.look()
		return nil, nil
	case cmd == "upgrade --download-only":
		img := f.pull()
		if img.Digest == f.booted.img.Digest {
			return []byte("No update available."), nil
		}
		f.staged = &deployment{ref: f.spec, img: img, locked: true}
		return nil, nil
	case cmd == "upgrade --from-downloaded":
		if f.staged == nil || !f.staged.locked {
			return nil, &bootc.ExecError{Args: args, ExitCode: 1, Stderr: "no downloaded deployment", Err: errors.New("exit status 1")}
		}
		f.staged.locked = false
		return nil, nil
	case cmd == "upgrade":
		img := f.pull()
		if img.Digest != f.booted.img.Digest {
			f.staged = &deployment{ref: f.spec, img: img}
		}
		return nil, nil
	case len(args) == 2 && args[0] == "switch":
		img, ok := f.Registry[args[1]]
		if !ok {
			return nil, &bootc.ExecError{Args: args, ExitCode: 1, Stderr: "manifest unknown", Err: errors.New("exit status 1")}
		}
		f.spec = args[1]
		f.pulled[f.spec] = img
		f.staged = &deployment{ref: args[1], img: img}
		return nil, nil
	case cmd == "rollback":
		if f.rollback == nil {
			return nil, &bootc.ExecError{Args: args, ExitCode: 1, Stderr: "No rollback available", Err: errors.New("exit status 1")}
		}
		f.queued = !f.queued
		return nil, nil
	}
	return nil, fmt.Errorf("fakebootc: unknown command %q", cmd)
}

func (f *Fake) entry(d *deployment) map[string]any {
	if d == nil {
		return nil
	}
	e := map[string]any{
		"image": map[string]any{
			"image":       map[string]any{"image": d.ref, "transport": "registry"},
			"version":     d.img.Version,
			"timestamp":   d.img.timestamp(),
			"imageDigest": d.img.Digest,
		},
		"cachedUpdate": nil,
		"incompatible": false,
		"pinned":       false,
		"store":        "ostreeContainer",
		"ostree": map[string]any{
			"checksum": Checksum(d.img), "deploySerial": 0, "stateroot": "default",
		},
	}
	if d.locked && !f.OldBootc {
		e["downloadOnly"] = true
	}
	if c, ok := f.cached[d.img.Digest]; ok {
		e["cachedUpdate"] = map[string]any{
			"image":       map[string]any{"image": d.ref, "transport": "registry"},
			"version":     c.Version,
			"timestamp":   c.timestamp(),
			"imageDigest": c.Digest,
		}
	}
	return e
}

func (f *Fake) status() ([]byte, error) {
	doc := map[string]any{
		"apiVersion": "org.containers.bootc/v1",
		"kind":       "BootcHost",
		"metadata":   map[string]any{"name": "host"},
		"spec": map[string]any{
			"image":     map[string]any{"image": f.spec, "transport": "registry"},
			"bootOrder": "default",
		},
		"status": map[string]any{
			"staged":         f.entry(f.staged),
			"booted":         f.entry(f.booted),
			"rollback":       f.entry(f.rollback),
			"rollbackQueued": f.queued,
			"type":           "bootcHost",
		},
	}
	return json.Marshal(doc)
}
