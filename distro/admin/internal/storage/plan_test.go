// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"errors"
	"testing"
)

const tb = 1000 * 1000 * 1000 * 1000

func gib(n uint64) uint64 { return n << 30 }

func TestPlans(t *testing.T) {
	four := []uint64{gib(4000), gib(4000), gib(4000), gib(4000)}
	for _, c := range []struct {
		goal      string
		sizes     []uint64
		layout    string
		capacity  uint64
		tolerates int
		unused    uint64
	}{
		{GoalMaxSpace, []uint64{gib(1000)}, "btrfs single/dup", gib(1000), 0, 0},
		{GoalMaxSpace, []uint64{gib(1000), gib(3000)}, "btrfs single/raid1", gib(4000), 0, 0},
		{GoalMirror, []uint64{gib(2000), gib(2000)}, "btrfs raid1/raid1", gib(2000), 1, 0},
		// btrfs raid1 on 1+1+4: the 4 can only pair with what the others have.
		{GoalMirror, []uint64{gib(1000), gib(1000), gib(4000)}, "btrfs raid1/raid1", gib(2000), 1, gib(2000)},
		{GoalMirror, []uint64{gib(2000), gib(2000), gib(2000)}, "btrfs raid1/raid1", gib(3000), 1, 0},
		{GoalBalanced, []uint64{gib(2000), gib(2000)}, "btrfs raid1/raid1", gib(2000), 1, 0},
		{GoalBalanced, []uint64{gib(4000), gib(4000), gib(4000)}, "mdadm raid5, btrfs single/dup", gib(8000), 1, 0},
		{GoalBalanced, []uint64{gib(4000), gib(4000), gib(8000)}, "mdadm raid5, btrfs single/dup", gib(8000), 1, gib(4000)},
		{GoalSafe, []uint64{gib(3000), gib(3000), gib(3000)}, "btrfs raid1c3/raid1c3", gib(3000), 2, 0},
		{GoalSafe, four, "mdadm raid6, btrfs single/dup", gib(8000), 2, 0},
	} {
		p, err := Compute(c.goal, c.sizes)
		if err != nil {
			t.Fatalf("%s %v: %v", c.goal, c.sizes, err)
		}
		if p.Layout.Describe() != c.layout || p.Capacity != c.capacity || p.Tolerates != c.tolerates || p.Unused != c.unused {
			t.Errorf("%s %v: %s cap %d tol %d unused %d; want %s %d %d %d", c.goal, c.sizes,
				p.Layout.Describe(), p.Capacity>>30, p.Tolerates, p.Unused>>30,
				c.layout, c.capacity>>30, c.tolerates, c.unused>>30)
		}
	}
}

func TestNotEnoughDisks(t *testing.T) {
	for _, c := range []struct {
		goal string
		n    int
	}{{GoalMirror, 1}, {GoalBalanced, 1}, {GoalSafe, 2}} {
		sizes := make([]uint64, c.n)
		for i := range sizes {
			sizes[i] = gib(100)
		}
		if _, err := Compute(c.goal, sizes); !errors.Is(err, ErrDisks) {
			t.Errorf("%s on %d disks: %v", c.goal, c.n, err)
		}
	}
	if _, err := Compute("fast", []uint64{gib(1)}); err == nil {
		t.Error("unknown goal accepted")
	}
	if _, err := Compute(GoalMaxSpace, []uint64{1 << 20}); err == nil {
		t.Error("a 1 MiB disk accepted")
	}
	_ = tb
}
