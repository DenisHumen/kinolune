// SPDX-License-Identifier: MPL-2.0

// Package notify keeps the notices of Kinolune OS (DIST-016): a disk of a
// pool failed, SMART warns, a scrub found errors, a disk is filling up.
// Producers (mdadm --monitor, smartd, the maintenance timers) add notices
// with `alpha-notify`; the admin page lists them and marks them read; a
// notice can also go out to ntfy.
//
// Notices are one JSON file under a lock, so the root producers and the
// admin daemon (group alpha-admin) share it. The same problem (Key) is one
// notice: it is counted and raised again, not repeated.
package notify

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"
)

// Levels.
const (
	Info     = "info"
	Warning  = "warning"
	Critical = "critical"
)

// Codes: what happened; the admin page and ntfy word them.
const (
	CodeRAIDDegraded = "raid_degraded"
	CodeRAIDFailed   = "raid_disk_failed"
	CodeRAIDRebuilt  = "raid_rebuilt"
	CodeSMART        = "disk_smart"
	CodeSpaceLow     = "space_low"
	CodeSpaceFull    = "space_full"
	CodeScrubErrors  = "scrub_errors"
	CodeNoReserve    = "no_reserve"
	CodePoolChange   = "pool_change"
	// Media archives (DIST-023).
	CodeArchiveDegraded = "archive_degraded"
	CodeArchiveHeld     = "archive_held"
	CodeArchiveFailed   = "archive_failed"
	CodeArchiveLost     = "archive_lost"

	// Snapshots and backups (DIST-027).
	CodeSnapshotFailed    = "snapshot_failed"
	CodeSnapshotsPruned   = "snapshots_pruned"
	CodeSnapshotsFloor    = "snapshots_floor"
	CodeMassChange        = "mass_change"
	CodePoolFullOfFiles   = "pool_full_of_files"
	CodeClockWrong        = "clock_wrong"
	CodeBackupKeyWaits    = "backup_key_waits"
	CodeBackupFailed      = "backup_failed"
	CodeBackupStale       = "backup_stale"
	CodeBackupCheckFailed = "backup_check_failed"
	CodeBackupDiskDone    = "backup_disk_done"
	CodeRestoreDone       = "restore_done"
	CodeRestoreFailed     = "restore_failed"

	// One disk (DIST-070).
	CodeDiskCheck   = "disk_check_failed"
	CodeSpareUsed   = "spare_used"
	CodeSpareFailed = "spare_failed"

	// CodeTest is never stored: a person looks whether notices arrive.
	CodeTest = "test"

	// The uninterruptible power supply (DIST-076).
	CodeUPSBattery  = "ups_on_battery"
	CodeUPSBack     = "ups_power_back"
	CodeUPSShutdown = "ups_shutdown"
	CodeUPSOld      = "ups_battery_old"
	CodeUPSLost     = "ups_lost"

	// How the computer went down the last time (BUG-852).
	CodeStoppedHard = "stopped_hard"
	CodeCrashed     = "crashed"
)

// Notice is one problem.
type Notice struct {
	ID     string            `json:"id"`
	Key    string            `json:"key"`
	Code   string            `json:"code"`
	Level  string            `json:"level"`
	Params map[string]string `json:"params,omitempty"`
	// First and Last: when it was seen first and last; Count: how often.
	First time.Time `json:"first"`
	Last  time.Time `json:"last"`
	Count int       `json:"count"`
	Read  bool      `json:"read"`
	// Alarm: when it was new or got worse; that is told outside (DIST-073).
	Alarm time.Time `json:"alarm,omitzero"`
}

// Store is the file of notices in Dir.
type Store struct {
	Dir string
	// Max notices kept (default 200); the oldest read ones go first.
	Max int
	Now func() time.Time
}

// DefaultDir is where Kinolune OS keeps them.
const DefaultDir = "/var/lib/alpha/notify"

func (s *Store) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

func (s *Store) path() string { return filepath.Join(s.Dir, "notices.json") }

// locked runs f with the notices under an exclusive lock.
func (s *Store) locked(f func([]Notice) ([]Notice, error)) error {
	if err := os.MkdirAll(s.Dir, 0o770); err != nil {
		return err
	}
	lf, err := os.OpenFile(filepath.Join(s.Dir, "notices.lock"), os.O_RDWR|os.O_CREATE, 0o660)
	if err != nil {
		return err
	}
	defer lf.Close()
	// Shared by root producers and the admin (group): whatever the umask.
	_ = lf.Chmod(0o660)
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	list, err := s.read()
	if err != nil {
		return err
	}
	out, err := f(list)
	if err != nil || out == nil {
		return err
	}
	data, err := json.MarshalIndent(out, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path() + ".tmp"
	if err := os.WriteFile(tmp, append(data, '\n'), 0o660); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o660); err != nil {
		return err
	}
	return os.Rename(tmp, s.path())
}

func (s *Store) read() ([]Notice, error) {
	data, err := os.ReadFile(s.path())
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var list []Notice
	if err := json.Unmarshal(data, &list); err != nil {
		// A damaged file must not stop new notices: start over, keep it aside.
		_ = os.Rename(s.path(), s.path()+".bad")
		return nil, nil
	}
	return list, nil
}

// Add records a notice. The same Key raises the existing one again (unread,
// counted, the higher level kept). Returns the notice and whether it is new
// or got worse (worth sending out).
func (s *Store) Add(n Notice) (Notice, bool, error) {
	if n.Key == "" || n.Code == "" {
		return Notice{}, false, errors.New("notice needs a key and a code")
	}
	if n.Level == "" {
		n.Level = Warning
	}
	if strings.Contains(texts["en"][n.Code][1], "{why}") && n.Params["reason"] == "" {
		// The web control has its own words for the reason (BUG-970).
		p := map[string]string{}
		maps.Copy(p, n.Params)
		p["reason"] = why(n.Params)
		n.Params = p
	}
	var out Notice
	var fresh bool
	err := s.locked(func(list []Notice) ([]Notice, error) {
		now := s.now()
		i := slices.IndexFunc(list, func(o Notice) bool { return o.Key == n.Key })
		if i >= 0 {
			o := &list[i]
			fresh = o.Read || rank(n.Level) > rank(o.Level)
			if fresh {
				o.Alarm = now
			}
			if rank(n.Level) > rank(o.Level) {
				o.Level = n.Level
			}
			o.Code, o.Params, o.Last, o.Read = n.Code, n.Params, now, false
			o.Count++
			out = *o
			return list, nil
		}
		n.ID = newID()
		n.First, n.Last, n.Alarm, n.Count, n.Read = now, now, now, 1, false
		list = append(list, n)
		out, fresh = n, true
		return s.trim(list), nil
	})
	return out, fresh, err
}

// Resolve drops the notice with key (the problem is gone, e.g. the array
// rebuilt or the disk has room again). Unknown keys are fine.
func (s *Store) Resolve(key string) error {
	gone := func(o Notice) bool { return o.Key == key }
	return s.locked(func(list []Notice) ([]Notice, error) {
		if !slices.ContainsFunc(list, gone) {
			return nil, nil // not written: each write starts kinolune-notify.path
		}
		return slices.DeleteFunc(list, gone), nil
	})
}

// List returns the notices, newest first.
func (s *Store) List() ([]Notice, error) {
	list, err := s.read()
	if err != nil {
		return nil, err
	}
	slices.SortFunc(list, func(a, b Notice) int { return b.Last.Compare(a.Last) })
	return list, nil
}

// MarkRead marks the notice id read.
func (s *Store) MarkRead(id string) error {
	found := false
	err := s.locked(func(list []Notice) ([]Notice, error) {
		for i := range list {
			if list[i].ID == id {
				list[i].Read, found = true, true
			}
		}
		return list, nil
	})
	if err == nil && !found {
		return fmt.Errorf("no notice %q", id)
	}
	return err
}

func (s *Store) trim(list []Notice) []Notice {
	max := s.Max
	if max <= 0 {
		max = 200
	}
	for len(list) > max {
		// Oldest read one, else the oldest.
		i := slices.IndexFunc(list, func(o Notice) bool { return o.Read })
		if i < 0 {
			i = 0
		}
		list = slices.Delete(list, i, i+1)
	}
	return list
}

func rank(level string) int {
	switch level {
	case Critical:
		return 2
	case Warning:
		return 1
	}
	return 0
}

func newID() string {
	var b [8]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}
