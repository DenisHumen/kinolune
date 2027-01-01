// SPDX-License-Identifier: MPL-2.0

// Package snapshots makes, keeps and gives back the read-only btrfs
// snapshots of the pools (DIST-027). They live outside the shared folder,
// in /var/srv/pools/<pool>/snapshots/<subvolume>/<time>; the media ones are
// bind-mounted read-only as <media>/<pool>/.snapshots, where Samba's
// shadow_copy2 shows them as "Previous Versions". An SMB client can neither
// rename nor delete them.
package snapshots

import (
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
)

// Layout of a snapshot's name: UTC, as `shadow:format` in samba.Render.
const Layout = "20060102T150405Z"

// Subvolumes that get snapshots. "backups" holds other machines' copies.
// "shares" has the shared folders people made (DIST-047).
var Subvolumes = []string{"media", "photos", samba.FoldersDir}

// SystemPool is the system disk among the pools: it has the personal folders
// (system.go). No pool can have this name.
const SystemPool = "@system"

// UsersSubvolume has the personal folders.
const UsersSubvolume = "users"

// Of the pool: its subvolumes that get snapshots.
func Of(pool string) []string {
	if pool == SystemPool {
		return []string{UsersSubvolume}
	}
	return Subvolumes
}

// Policy is how often a subvolume is snapshotted and what is kept.
type Policy struct {
	Enabled bool `json:"enabled"`
	// Hourly, Daily, Weekly: how many hours, days, weeks keep their newest
	// snapshot. Hourly 0: one snapshot a day.
	Hourly int `json:"hourly"`
	Daily  int `json:"daily"`
	Weekly int `json:"weekly"`
	// Protect: days whose snapshots are never deleted automatically, however
	// full the pool is: otherwise ransomware that rewrites the files would
	// itself push out the good versions.
	Protect int `json:"protect"`
}

// DefaultPolicy: films are big and rarely change, so their snapshots are
// kept for a shorter time (a deleted film holds its space until then).
func DefaultPolicy(subvolume string) Policy {
	if subvolume == "media" {
		return Policy{Enabled: true, Daily: 7, Weekly: 4, Protect: 3}
	}
	return Policy{Enabled: true, Hourly: 24, Daily: 14, Weekly: 8, Protect: 7}
}

// Check refuses a policy that keeps nothing or absurdly much.
func (p Policy) Check() error {
	if p.Hourly < 0 || p.Hourly > 168 || p.Daily < 1 || p.Daily > 90 || p.Weekly < 0 || p.Weekly > 104 {
		return errors.New("keep 0–168 hourly, 1–90 daily and 0–104 weekly snapshots")
	}
	if p.Protect < 1 || p.Protect > 30 {
		return errors.New("protect 1–30 days")
	}
	return nil
}

// Weakens: q keeps less than p.
func (p Policy) Weakens(q Policy) bool {
	return p.Enabled && !q.Enabled || q.Hourly < p.Hourly || q.Daily < p.Daily || q.Weekly < p.Weekly || q.Protect < p.Protect
}

// Protected: t is inside the protected days.
func (p Policy) Protected(t, now time.Time) bool {
	return t.After(now.AddDate(0, 0, -p.Protect))
}

// Due: a new snapshot is wanted, the newest one being last (zero: none).
func (p Policy) Due(last, now time.Time) bool {
	if !p.Enabled {
		return false
	}
	if last.IsZero() {
		return true
	}
	if p.Hourly > 0 {
		return hour(last) != hour(now)
	}
	return day(last) != day(now)
}

func hour(t time.Time) string { return t.Local().Format("2006010215") }
func day(t time.Time) string  { return t.Local().Format("20060102") }
func week(t time.Time) string {
	y, w := t.Local().ISOWeek()
	return fmt.Sprintf("%dw%d", y, w)
}

// Expired are the snapshots (of times) the policy no longer keeps, oldest
// first. The count is of hours, days and weeks that have a snapshot, so a
// NAS that was off for a month, or whose clock jumped, loses nothing.
func (p Policy) Expired(times []time.Time, now time.Time) []time.Time {
	ts := slices.Clone(times)
	slices.SortFunc(ts, func(a, b time.Time) int { return b.Compare(a) })
	type rule struct {
		n    int
		of   func(time.Time) string
		last string
	}
	rules := []*rule{{n: p.Hourly, of: hour}, {n: p.Daily, of: day}, {n: p.Weekly, of: week}}
	var out []time.Time
	for i, t := range ts {
		keep := i == 0 || p.Protected(t, now)
		for _, r := range rules {
			if k := r.of(t); r.n > 0 && k != r.last {
				r.last = k
				r.n--
				keep = true
			}
		}
		if !keep {
			out = append(out, t)
		}
	}
	slices.Reverse(out)
	return out
}
