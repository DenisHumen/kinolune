// SPDX-License-Identifier: MPL-2.0

// Package backup makes encrypted copies of the pools on another disk, on
// another NAS or in an S3 bucket with restic, checks them and restores them, on a new machine
// too (DIST-027). It always copies a snapshot, never a live subvolume.
//
// Each target is a restic repository of its own with two keys: the machine
// key in a root-only file, and the recovery key, shown to the owner once and
// never stored. Without the recovery key and without this NAS nobody can
// read the copy.
package backup

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Kinds of targets.
const (
	KindUSB  = "usb"
	KindS3   = "s3"
	KindSFTP = "sftp" // another NAS
)

// Schedules.
const (
	Daily  = "daily"
	Weekly = "weekly"
)

// SourceUsers are the personal folders, SourceServer the media server; the
// others are "<pool>/<subvolume>".
const SourceUsers = "users"

// Folder on a disk that holds the repositories of each NAS.
const Folder = "Kinolune Backup"

// Errors.
var (
	ErrNotFound = snapshots.ErrNotFound
	ErrInvalid  = snapshots.ErrInvalid
	ErrBusy     = snapshots.ErrBusy
	// ErrExists: the place already has copies: connect to them instead.
	ErrExists = errors.New("there are copies in this place already")
)

// Spec is where a target is; the secret of S3 comes separately.
type Spec struct {
	Name string `json:"name"`
	Kind string `json:"kind"`
	// Disk: filesystem UUID; Folder: the NAS's folder in it.
	Disk   string `json:"disk,omitempty"`
	Folder string `json:"folder,omitempty"`
	// S3: https://host, bucket, folder in it, region.
	Endpoint string `json:"endpoint,omitempty"`
	Bucket   string `json:"bucket,omitempty"`
	Prefix   string `json:"prefix,omitempty"`
	Region   string `json:"region,omitempty"`
	// SFTP: another NAS, the folder there (from the user's home, or from the
	// root with a slash) and the key that machine must have.
	Host    string `json:"host,omitempty"`
	Port    int    `json:"port,omitempty"`
	User    string `json:"user,omitempty"`
	Path    string `json:"path,omitempty"`
	HostKey string `json:"host_key,omitempty"`
	// What and when.
	Sources []string `json:"sources"`
	Every   string   `json:"every"`
	At      string   `json:"at"`
	Enabled bool     `json:"enabled"`
}

// Secret of an S3 target, or the password that lets our key in on another
// NAS: that one is used once and never stored.
type Secret struct {
	AccessKey string `json:"access_key,omitempty"`
	SecretKey string `json:"secret_key,omitempty"`
	Password  string `json:"password,omitempty"`
}

// Target is a configured place for copies.
type Target struct {
	ID string `json:"id"`
	Spec
	Created time.Time `json:"created"`
	// Confirmed: the owner typed back the end of the recovery key; the job
	// does not run before that.
	Confirmed bool `json:"confirmed"`
	// Warnings about the place: "unversioned", "can_delete_versions", "http",
	// "can_delete_copies".
	Warnings []string `json:"warnings,omitempty"`
	// RecoveryID is restic's id of the recovery key; Tail its last group,
	// until confirmed.
	RecoveryID string `json:"recovery_id,omitempty"`
	Tail       string `json:"tail,omitempty"`
	// Pending is a new recovery key nobody has confirmed yet: the one before
	// it works until then, and so does the job.
	Pending *PendingKey `json:"pending_key,omitempty"`
	// Retired keys are still to be removed from the repository (it was out of
	// reach when the new one was confirmed).
	Retired []string `json:"retired_keys,omitempty"`
}

// PendingKey is a new recovery key that waits for its last group.
type PendingKey struct {
	ID    string    `json:"id"`
	Tail  string    `json:"tail,omitempty"`
	Since time.Time `json:"since"`
}

// Copy is one restic snapshot.
type Copy struct {
	ID    string    `json:"id"`
	Time  time.Time `json:"time"`
	Host  string    `json:"host"`
	Files int64     `json:"files"`
	Bytes int64     `json:"bytes"`
	// Sources in it.
	Sources []string `json:"sources"`
}

// Status of a target.
type Status struct {
	Running bool    `json:"running"`
	Phase   string  `json:"phase,omitempty"` // backup, check, prune, trial
	Percent float64 `json:"percent"`
	// Started: the last attempt; Success: the last good copy.
	Started time.Time `json:"started,omitzero"`
	Success time.Time `json:"success,omitzero"`
	// Error of the last attempt: a code (ErrorCode) and what was said.
	Error   string `json:"error,omitempty"`
	Details string `json:"details,omitempty"`
	// Checked: the structure; DataChecked: a part of the data was read back;
	// Trial: files restored and compared.
	Checked     time.Time `json:"checked,omitzero"`
	DataChecked time.Time `json:"data_checked,omitzero"`
	DataPart    int       `json:"data_part,omitempty"`
	Trial       time.Time `json:"trial,omitzero"`
	Pruned      time.Time `json:"pruned,omitzero"`
	// CheckError: the copy is damaged. It stays until what failed is good
	// again: Suspect files are tried first, and if they are no longer in the
	// copy, all the data has to be read once more (Unread parts are left).
	CheckError string   `json:"check_error,omitempty"`
	Suspect    []string `json:"suspect,omitempty"`
	Unread     int      `json:"unread,omitempty"`
	// Added: bytes sent by the last copy.
	Added  int64  `json:"added,omitempty"`
	Copies []Copy `json:"copies"`
}

// View is a target for the admin page.
type View struct {
	Target
	Status Status `json:"status"`
}

// Restore is a restoring of files from a copy.
type Restore struct {
	ID     string `json:"id"`
	Target string `json:"target"`
	Name   string `json:"name"`
	Copy   string `json:"copy"`
	Source string `json:"source"`
	// Pool and Subvolume to put it in (not for "users").
	Pool      string    `json:"pool,omitempty"`
	Subvolume string    `json:"subvolume,omitempty"`
	State     string    `json:"state"` // queued, running, done, failed
	Percent   float64   `json:"percent"`
	Started   time.Time `json:"started,omitzero"`
	Finished  time.Time `json:"finished,omitzero"`
	Files     int       `json:"files,omitempty"`
	// Where the files are.
	Where   string `json:"where,omitempty"`
	Error   string `json:"error,omitempty"`
	Details string `json:"details,omitempty"`
}

var (
	idRE     = regexp.MustCompile(`^[a-z0-9]{10}$`)
	uuidRE   = regexp.MustCompile(`^[0-9A-Fa-f][0-9A-Fa-f-]{3,40}$`)
	bucketRE = regexp.MustCompile(`^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$`)
	prefixRE = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$`)
	regionRE = regexp.MustCompile(`^[a-z0-9-]{1,40}$`)
	folderRE = regexp.MustCompile(`^[\pL\pN_][\pL\pN _.-]{0,63}$`)
	keyRE    = regexp.MustCompile(`^[!-~]{1,256}$`)
	copyRE   = regexp.MustCompile(`^[0-9a-f]{64}$`)
	atRE     = regexp.MustCompile(`^([01]\d|2[0-3]):[0-5]\d$`)
)

// ValidID of a target or a restore (a systemd instance and a file name).
func ValidID(id string) bool { return idRE.MatchString(id) }

func invalid(format string, a ...any) error {
	return fmt.Errorf("%w: %s", ErrInvalid, fmt.Sprintf(format, a...))
}

// Check the fields that come from the page.
func (s Spec) Check() error {
	if n := utf8.RuneCountInString(s.Name); n < 1 || n > 40 || strings.ContainsFunc(s.Name, func(r rune) bool { return r < ' ' || r == 0x7f }) {
		return invalid("name: 1–40 characters")
	}
	switch s.Kind {
	case KindUSB:
		if !uuidRE.MatchString(s.Disk) {
			return invalid("choose a disk")
		}
		if !folderRE.MatchString(s.Folder) {
			return invalid("bad folder")
		}
	case KindS3:
		u, err := url.Parse(s.Endpoint)
		if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Hostname() == "" || u.User != nil || strings.Trim(u.Path, "/") != "" || u.RawQuery != "" || u.Fragment != "" {
			return invalid("endpoint: https://host, without a path")
		}
		if !bucketRE.MatchString(s.Bucket) {
			return invalid("bad bucket name")
		}
		if !prefixRE.MatchString(s.Prefix) || len(s.Prefix) > 200 {
			return invalid("bad folder in the bucket")
		}
		if s.Region != "" && !regionRE.MatchString(s.Region) {
			return invalid("bad region")
		}
	case KindSFTP:
		if err := s.checkSFTP(); err != nil {
			return err
		}
	default:
		return invalid("kind: usb, sftp or s3")
	}
	if s.Every != Daily && s.Every != Weekly {
		return invalid("every: daily or weekly")
	}
	if !atRE.MatchString(s.At) {
		return invalid("at: HH:MM")
	}
	return checkSources(s.Sources)
}

func checkSources(src []string) error {
	if len(src) == 0 {
		return invalid("choose what to copy")
	}
	for i, s := range src {
		if slices.Contains(src[:i], s) {
			return invalid("%q twice", s)
		}
		if err := checkSource(s); err != nil {
			return err
		}
	}
	return nil
}

func checkSource(s string) error {
	if s == SourceUsers || s == SourceServer {
		return nil
	}
	pool, sv, ok := strings.Cut(s, "/")
	if !ok || storage.ValidName(pool) != nil || !slices.Contains(snapshots.Subvolumes, sv) {
		return invalid("unknown source %q", s)
	}
	return nil
}

func (s Secret) check(kind string) error {
	if kind == KindSFTP {
		if len(s.Password) > 256 || strings.ContainsFunc(s.Password, unicode.IsControl) {
			return invalid("bad password")
		}
		return nil
	}
	if !keyRE.MatchString(s.AccessKey) || !keyRE.MatchString(s.SecretKey) {
		return invalid("the access key and its secret are needed")
	}
	return nil
}

// Period between two copies.
func (s Spec) Period() time.Duration {
	if s.Every == Weekly {
		return 7 * 24 * time.Hour
	}
	return 24 * time.Hour
}

// known: a date later than now was written under a wrong clock and says
// nothing: whatever it stands for is due again.
func (st Status) known(now time.Time) Status {
	for _, t := range []*time.Time{&st.Started, &st.Success, &st.Checked, &st.DataChecked, &st.Trial, &st.Pruned} {
		if t.After(now.Add(5 * time.Minute)) {
			*t = time.Time{}
		}
	}
	return st
}

// Due: a copy is wanted now: the hour has passed since the last attempt, and
// for a weekly one a week since the last good copy. A failed one is tried
// again every three hours.
func (t Target) Due(st Status, now time.Time) bool {
	if !t.Enabled || !t.Confirmed || st.Running {
		return false
	}
	st = st.known(now)
	if st.Started.IsZero() {
		return true
	}
	if st.Error != "" {
		return now.Sub(st.Started) >= 3*time.Hour
	}
	var h, m int
	_, _ = fmt.Sscanf(t.At, "%d:%d", &h, &m)
	now = now.Local()
	slot := time.Date(now.Year(), now.Month(), now.Day(), h, m, 0, 0, time.Local)
	if slot.After(now) {
		slot = slot.AddDate(0, 0, -1)
	}
	if !st.Started.Before(slot) {
		return false
	}
	return t.Every == Daily || slot.Sub(st.Success) >= 6*24*time.Hour+12*time.Hour
}

// Stale: no good copy for three periods (a disk that is plugged in by hand:
// two weeks at least). The first copy may take days: while it runs, the time
// counts from its start.
func (t Target) Stale(st Status, now time.Time) bool {
	if !t.Enabled || !t.Confirmed {
		return false
	}
	limit := 3 * t.Period()
	if t.Kind == KindUSB {
		limit = max(limit, 14*24*time.Hour)
	}
	st = st.known(now)
	last := st.Success
	if last.IsZero() {
		last = t.Created
	}
	if st.Running {
		last, limit = st.Started, max(limit, 14*24*time.Hour)
	}
	return last.After(now.Add(5*time.Minute)) || now.Sub(last) > limit
}

// --- files -----------------------------------------------------------------------------

func (m *Manager) file(parts ...string) string {
	return filepath.Join(append([]string{m.Dir}, parts...)...)
}

func readJSON(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

// writeSecret writes v root-only, its folder too.
func writeSecret(path string, v any) error {
	b, ok := v.([]byte)
	if !ok {
		var err error
		if b, err = json.MarshalIndent(v, "", "  "); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	return samba.WriteAtomic(path, b, 0o600)
}

// Target reads one target.
func (m *Manager) Target(id string) (Target, error) {
	var t Target
	if !ValidID(id) {
		return t, invalid("bad id")
	}
	if err := readJSON(m.file("targets", id+".json"), &t); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return t, fmt.Errorf("%w: backup %s", ErrNotFound, id)
		}
		return t, err
	}
	return t, nil
}

func (m *Manager) saveTarget(t Target) error { return writeSecret(m.file("targets", t.ID+".json"), t) }

// Targets, the oldest first.
func (m *Manager) Targets() []Target {
	fs, _ := filepath.Glob(m.file("targets", "*.json"))
	var out []Target
	for _, f := range fs {
		if t, err := m.Target(strings.TrimSuffix(filepath.Base(f), ".json")); err == nil {
			out = append(out, t)
		} else {
			m.log().Error("target unreadable", "file", f, "err", err)
		}
	}
	slices.SortFunc(out, func(a, b Target) int { return a.Created.Compare(b.Created) })
	return out
}

func (m *Manager) status(id string) Status {
	var st Status
	_ = readJSON(m.file("state", id+".json"), &st)
	if st.Copies == nil {
		st.Copies = []Copy{}
	}
	return st
}

func (m *Manager) saveStatus(id string, st Status) error {
	return writeSecret(m.file("state", id+".json"), st)
}

type progress struct {
	Phase   string  `json:"phase"`
	Percent float64 `json:"percent"`
}

// view of t without what only the owner may know.
func (m *Manager) view(t Target) View {
	v := View{Target: t, Status: m.status(t.ID).known(m.now())}
	v.Tail = ""
	if t.Pending != nil {
		v.Pending = &PendingKey{ID: t.Pending.ID, Since: t.Pending.Since}
	}
	return v
}

// Views are the targets with their state and the progress of a running job.
func (m *Manager) Views() []View {
	out := []View{}
	for _, t := range m.Targets() {
		v := m.view(t)
		if v.Status.Running {
			var p progress
			if readJSON(filepath.Join(m.RunDir, "progress-"+t.ID), &p) == nil {
				v.Status.Phase, v.Status.Percent = p.Phase, p.Percent
			}
		}
		out = append(out, v)
	}
	return out
}

// Restores, the newest first.
func (m *Manager) Restores() []Restore {
	fs, _ := filepath.Glob(m.file("restores", "*.json"))
	out := []Restore{}
	for _, f := range fs {
		var r Restore
		if readJSON(f, &r) != nil {
			continue
		}
		if r.State == "running" {
			var p progress
			if readJSON(filepath.Join(m.RunDir, "progress-"+r.ID), &p) == nil {
				r.Percent = p.Percent
			}
		}
		out = append(out, r)
	}
	slices.SortFunc(out, func(a, b Restore) int { return b.Started.Compare(a.Started) })
	return out
}

func (m *Manager) saveRestore(r Restore) error {
	return writeSecret(m.file("restores", r.ID+".json"), r)
}
