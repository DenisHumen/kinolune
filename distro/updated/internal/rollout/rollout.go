// SPDX-License-Identifier: MPL-2.0

// Package rollout is the staged rollout of OS updates (DIST-012): a signed
// manifest per channel says which image digest is released, to what share
// of devices, and can stop the rollout (halt). The agent installs an
// update on its own only when the manifest lets this device have it.
//
// The manifest, `<channel>.json`, and its minisign signature,
// `<channel>.json.minisig`, are served next to each other (GitHub Pages,
// SITE-004). A device's cohort is sha256(machine id, digest) mod 100: a
// new release picks a new set of early devices, and a device keeps its
// place within one release.
package rollout

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

// Manifest is `<channel>.json`.
type Manifest struct {
	// Version of the format: 1.
	Version int `json:"version"`
	// Channel the manifest is for; must be the one asked for.
	Channel string `json:"channel"`
	// Digest of the released image (`sha256:…`).
	Digest string `json:"digest"`
	// OSVersion of that image, for people.
	OSVersion string `json:"os_version,omitempty"`
	// Percent of devices that get it now, 0–100.
	Percent int `json:"percent"`
	// Halt stops the rollout: no device installs it, not even by hand.
	Halt bool `json:"halt"`
	// IssuedAt orders manifests: an older one never replaces a newer one
	// (a replayed manifest cannot lift a halt).
	IssuedAt time.Time `json:"issued_at"`
	// Note says why, for the log and the admin UI.
	Note string `json:"note,omitempty"`
	// Notes are the release notes of the image, by language ("ru", "en",
	// "uk"; DIST-036): shown on the device's own screen before an update.
	Notes map[string]string `json:"notes,omitempty"`
	// Size of the image download in bytes, for people; 0 when unknown.
	Size int64 `json:"size,omitempty"`
}

// Limits of the release notes: a manifest is fetched every few hours.
const (
	maxNotesLangs = 8
	maxNotesLen   = 8 << 10
)

// Parse reads and checks a manifest.
func Parse(data []byte) (*Manifest, error) {
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("manifest: %w", err)
	}
	switch {
	case m.Version != 1:
		return nil, fmt.Errorf("manifest: version %d is not supported", m.Version)
	case m.Channel == "":
		return nil, errors.New("manifest: no channel")
	case !strings.HasPrefix(m.Digest, "sha256:") && !m.Halt:
		return nil, errors.New("manifest: digest is not sha256:…")
	case m.Percent < 0 || m.Percent > 100:
		return nil, fmt.Errorf("manifest: percent %d is not 0–100", m.Percent)
	case m.IssuedAt.IsZero():
		return nil, errors.New("manifest: no issued_at")
	case m.Size < 0:
		return nil, errors.New("manifest: negative size")
	case len(m.Notes) > maxNotesLangs:
		return nil, fmt.Errorf("manifest: notes in %d languages, at most %d", len(m.Notes), maxNotesLangs)
	}
	for lang, text := range m.Notes {
		if len(lang) == 0 || len(lang) > 8 || len(text) > maxNotesLen {
			return nil, fmt.Errorf("manifest: notes %q are too long", lang)
		}
	}
	return &m, nil
}

// Cohort is this device's place in the rollout of digest, 0–99.
func Cohort(machineID, digest string) int {
	h := sha256.Sum256([]byte(strings.TrimSpace(machineID) + "\n" + digest))
	return int(binary.BigEndian.Uint64(h[:8]) % 100)
}

// Reasons a device does not get an update yet.
const (
	// ReasonHalted: the manifest stopped the rollout.
	ReasonHalted = "halted"
	// ReasonNotReleased: the registry has an image the manifest does not
	// release (yet): the tag moved before the manifest.
	ReasonNotReleased = "not-released"
	// ReasonCohort: released, but not to this device yet.
	ReasonCohort = "cohort"
	// ReasonNoManifest: the manifest could not be read or verified.
	ReasonNoManifest = "no-manifest"
)

// Decision is whether this device installs the update with digest now.
type Decision struct {
	Allowed bool   `json:"allowed"`
	Reason  string `json:"reason,omitempty"`
	// Cohort of this device for the digest and the share released now.
	Cohort  int    `json:"cohort"`
	Percent int    `json:"percent"`
	Digest  string `json:"released_digest,omitempty"`
	Note    string `json:"note,omitempty"`
	Error   string `json:"error,omitempty"`
	// Notes and Size of the released image (DIST-036); only when the
	// decision is about that image.
	Notes map[string]string `json:"notes,omitempty"`
	Size  int64             `json:"size,omitempty"`
}

// Decide answers for digest on the device machineID.
func (m *Manifest) Decide(machineID, digest string) Decision {
	d := Decision{Cohort: Cohort(machineID, digest), Percent: m.Percent, Digest: m.Digest, Note: m.Note}
	if digest == m.Digest {
		d.Notes, d.Size = m.Notes, m.Size
	}
	switch {
	case m.Halt:
		d.Reason = ReasonHalted
	case digest != m.Digest:
		d.Reason = ReasonNotReleased
	case d.Cohort >= m.Percent:
		d.Reason = ReasonCohort
	default:
		d.Allowed = true
	}
	return d
}

// Source fetches and verifies manifests.
type Source struct {
	// URL of a manifest, `{channel}` replaced by the channel.
	URL string
	// Keys that may sign manifests; at least one.
	Keys []PublicKey
	// MachineID of this device (/etc/machine-id).
	MachineID string
	// Client defaults to a client with a 20 s timeout.
	Client *http.Client
	// MaxAge of a fetched manifest before it is fetched again (default 15m).
	MaxAge time.Duration
	// Now is the clock (tests replace it).
	Now func() time.Time

	mu     sync.Mutex
	cached map[string]cachedManifest
	newest map[string]time.Time
}

type cachedManifest struct {
	m  *Manifest
	at time.Time
}

func (s *Source) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

// Manifest of channel: fetched and verified, or cached for MaxAge.
func (s *Source) Manifest(ctx context.Context, channel string) (*Manifest, error) {
	maxAge := s.MaxAge
	if maxAge <= 0 {
		maxAge = 15 * time.Minute
	}
	s.mu.Lock()
	if c, ok := s.cached[channel]; ok && s.now().Sub(c.at) < maxAge {
		s.mu.Unlock()
		return c.m, nil
	}
	s.mu.Unlock()

	url := strings.ReplaceAll(s.URL, "{channel}", channel)
	data, err := s.get(ctx, url)
	if err != nil {
		return nil, err
	}
	sig, err := s.get(ctx, url+".minisig")
	if err != nil {
		return nil, err
	}
	if _, err := Verify(data, sig, s.Keys); err != nil {
		return nil, fmt.Errorf("manifest %s: %w", channel, err)
	}
	m, err := Parse(data)
	if err != nil {
		return nil, err
	}
	if m.Channel != channel {
		return nil, fmt.Errorf("manifest: for channel %q, not %q", m.Channel, channel)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.newest == nil {
		s.newest = map[string]time.Time{}
		s.cached = map[string]cachedManifest{}
	}
	if newest := s.newest[channel]; m.IssuedAt.Before(newest) {
		// A replay or a stale cache: keep the newer one.
		if c, ok := s.cached[channel]; ok {
			return c.m, nil
		}
		return nil, errors.New("manifest: older than one already seen")
	}
	s.newest[channel] = m.IssuedAt
	s.cached[channel] = cachedManifest{m: m, at: s.now()}
	return m, nil
}

// Decide answers for the update with digest on channel. Without a
// manifest the answer is "no" with ReasonNoManifest.
func (s *Source) Decide(ctx context.Context, channel, digest string) Decision {
	m, err := s.Manifest(ctx, channel)
	if err != nil {
		return Decision{Reason: ReasonNoManifest, Cohort: Cohort(s.MachineID, digest), Error: err.Error()}
	}
	return m.Decide(s.MachineID, digest)
}

func (s *Source) get(ctx context.Context, url string) ([]byte, error) {
	c := s.Client
	if c == nil {
		c = &http.Client{Timeout: 20 * time.Second}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	resp, err := c.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("GET %s: %s", url, resp.Status)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 64<<10))
}
