// SPDX-License-Identifier: MPL-2.0

// Package storage plans and creates the data pools of Kinolune OS
// (DIST-015, research 05 §3.1–3.2). The user picks a goal, not a RAID
// level; the plan says which layout that is on the chosen disks and how
// much space it gives, computed the way btrfs allocates (`btrfs filesystem
// usage`), so the number shown is the number they get.
package storage

import (
	"errors"
	"fmt"
	"slices"
	"strings"
)

// Goals the user chooses from.
const (
	// GoalMaxSpace: all the space, no copy (btrfs single, metadata
	// mirrored when there are two disks or more).
	GoalMaxSpace = "max_space"
	// GoalMirror: every file on two disks (btrfs raid1).
	GoalMirror = "mirror"
	// GoalBalanced: one disk may fail, most of the space stays (mdadm
	// RAID 5 under btrfs; on two disks the mirror).
	GoalBalanced = "balanced"
	// GoalSafe: two disks may fail (btrfs raid1c3 on three disks, mdadm
	// RAID 6 under btrfs on four or more).
	GoalSafe = "safe"
)

// Goals in the order the wizard shows them.
var Goals = []string{GoalMaxSpace, GoalMirror, GoalBalanced, GoalSafe}

// Layout is how a pool is built.
type Layout struct {
	// MDLevel: the mdadm array under btrfs ("raid5", "raid6"), or "" for
	// btrfs on the disks themselves.
	MDLevel string `json:"md_level,omitempty"`
	// Data and Metadata: btrfs profiles (single, dup, raid1, raid1c3).
	Data     string `json:"data"`
	Metadata string `json:"metadata"`
}

// Describe is the layout in the words of `mkfs.btrfs` and `mdadm`.
func (l Layout) Describe() string {
	if l.MDLevel != "" {
		return fmt.Sprintf("mdadm %s, btrfs %s/%s", l.MDLevel, l.Data, l.Metadata)
	}
	return fmt.Sprintf("btrfs %s/%s", l.Data, l.Metadata)
}

// Plan is what a goal gives on the chosen disks.
type Plan struct {
	Goal   string `json:"goal"`
	Layout Layout `json:"layout"`
	// Capacity for files, in bytes (data profile only; metadata takes a
	// little more, as `btrfs filesystem usage` shows).
	Capacity uint64 `json:"capacity"`
	// Tolerates: how many disks may fail without losing files.
	Tolerates int `json:"tolerates"`
	// Unused: bytes of the disks the layout cannot use (a bigger disk
	// beside smaller ones in RAID 5 or a mirror).
	Unused uint64 `json:"unused"`
}

// ErrDisks: the goal needs more disks than were chosen.
var ErrDisks = errors.New("not enough disks for this goal")

// MinDiskSize is the smallest disk a pool accepts (1 GiB).
const MinDiskSize = 1 << 30

// Compute plans goal on disks of the given sizes (bytes).
func Compute(goal string, sizes []uint64) (Plan, error) {
	n := len(sizes)
	if n == 0 {
		return Plan{}, ErrDisks
	}
	for _, s := range sizes {
		if s < MinDiskSize {
			return Plan{}, fmt.Errorf("a disk of %d bytes is too small for a pool", s)
		}
	}
	var total uint64
	for _, s := range sizes {
		total += s
	}
	p := Plan{Goal: goal}
	switch goal {
	case GoalMaxSpace:
		p.Layout = Layout{Data: "single", Metadata: "dup"}
		if n >= 2 {
			p.Layout.Metadata = "raid1"
		}
		p.Capacity = total
	case GoalMirror:
		if n < 2 {
			return Plan{}, fmt.Errorf("%w: a mirror needs 2", ErrDisks)
		}
		p.Layout = Layout{Data: "raid1", Metadata: "raid1"}
		p.Capacity = btrfsCopies(sizes, 2)
		p.Tolerates = 1
	case GoalBalanced:
		if n < 2 {
			return Plan{}, fmt.Errorf("%w: needs 2", ErrDisks)
		}
		if n == 2 {
			return Compute(GoalMirror, sizes)
		}
		p.Layout = Layout{MDLevel: "raid5", Data: "single", Metadata: "dup"}
		p.Capacity = uint64(n-1) * slices.Min(sizes)
		p.Tolerates = 1
	case GoalSafe:
		if n < 3 {
			return Plan{}, fmt.Errorf("%w: needs 3", ErrDisks)
		}
		if n == 3 {
			p.Layout = Layout{Data: "raid1c3", Metadata: "raid1c3"}
			p.Capacity = btrfsCopies(sizes, 3)
		} else {
			p.Layout = Layout{MDLevel: "raid6", Data: "single", Metadata: "dup"}
			p.Capacity = uint64(n-2) * slices.Min(sizes)
		}
		p.Tolerates = 2
	default:
		return Plan{}, fmt.Errorf("unknown goal %q (one of %s)", goal, strings.Join(Goals, ", "))
	}
	used := p.Capacity
	switch {
	case p.Layout.MDLevel == "raid5":
		used = uint64(n) * slices.Min(sizes)
	case p.Layout.MDLevel == "raid6":
		used = uint64(n) * slices.Min(sizes)
	case p.Layout.Data == "raid1":
		used = 2 * p.Capacity
	case p.Layout.Data == "raid1c3":
		used = 3 * p.Capacity
	}
	if used < total {
		p.Unused = total - used
	}
	return p, nil
}

// chunk is the allocation step of the model (1 GiB, btrfs' data chunk).
const chunk = 1 << 30

// btrfsCopies is the space for files with copies on different disks, the
// way btrfs allocates: each chunk goes to the disks with the most free
// space. (raid1 on 1+1+4 TB gives 2 TB, not 3.)
func btrfsCopies(sizes []uint64, copies int) uint64 {
	free := slices.Clone(sizes)
	var got uint64
	for {
		slices.SortFunc(free, func(a, b uint64) int {
			switch {
			case a > b:
				return -1
			case a < b:
				return 1
			}
			return 0
		})
		if free[copies-1] < chunk {
			return got
		}
		for i := range copies {
			free[i] -= chunk
		}
		got += chunk
	}
}
