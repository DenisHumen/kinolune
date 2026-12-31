// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// pretend is a mounted btrfs pool: disks of these sizes, used bytes of files,
// written copies times.
func pretend(sizes []uint64, used uint64, copies int) *fakeRun {
	show, out := "Label: 'kinolune-films'  uuid: 1111-2222\n", map[string]string{}
	for i, s := range sizes {
		show += fmt.Sprintf("\tdevid %4d size %d used %d path /dev/x%d\n", i+1, s-2<<30, used*uint64(copies)/uint64(len(sizes)), i+1)
		out[fmt.Sprintf("blockdev --getsize64 /dev/x%d", i+1)] = fmt.Sprintln(s)
	}
	out["btrfs filesystem show --raw"] = show
	out["btrfs filesystem df --raw"] = fmt.Sprintf("Data, RAID1: total=%d, used=%d\nSystem, RAID1: total=8388608, used=16384\nMetadata, RAID1: total=1073741824, used=%d\n", used, used, 1<<30)
	return &fakeRun{out: out}
}

func TestPlanWhole(t *testing.T) {
	mirror, single := "btrfs raid1/raid1", "btrfs single/dup"
	for name, c := range map[string]struct {
		layout string
		sizes  []uint64
		used   uint64
		copies int
		wish   Wish
		refuse string
		disks  int
		dies   int
	}{
		"a third disk":        {mirror, []uint64{tb, tb}, 900 << 30, 2, Wish{Add: []Disk{{Size: tb}}}, "", 3, 1},
		"mirror from single":  {single, []uint64{tb}, 500 << 30, 1, Wish{Goal: GoalMirror, Add: []Disk{{Size: tb}}}, "", 2, 1},
		"mirror on one disk":  {single, []uint64{tb}, 500 << 30, 1, Wish{Goal: GoalMirror}, RefuseTooFew, 0, 0},
		"half the space":      {single, []uint64{tb, tb}, 1500 << 30, 1, Wish{Goal: GoalMirror}, RefuseNoRoom, 2, 1},
		"a disk out":          {mirror, []uint64{tb, tb, tb}, 700 << 30, 2, Wish{Remove: []int{2}}, "", 2, 1},
		"a disk out, full":    {mirror, []uint64{tb, tb, tb}, 990 << 30, 2, Wish{Remove: []int{2}}, RefuseNoRoom, 2, 1},
		"all disks out":       {mirror, []uint64{tb, tb}, 1 << 30, 2, Wish{Remove: []int{1, 2}}, RefuseTooFew, 0, 0},
		"one for another":     {single, []uint64{tb}, 900 << 30, 1, Wish{Remove: []int{1}, Add: []Disk{{Size: 2 * tb}}}, "", 1, 0},
		"raid5 in place":      {mirror, []uint64{tb, tb, tb}, 1 << 30, 2, Wish{Goal: GoalBalanced}, RefuseNewPool, 0, 0},
		"safe on four":        {mirror, []uint64{tb, tb, tb, tb}, 100 << 30, 2, Wish{Goal: GoalSafe}, "", 4, 2},
		"nothing asked":       {mirror, []uint64{tb, tb}, 1 << 30, 2, Wish{}, RefuseNothing, 2, 1},
		"the same protection": {mirror, []uint64{tb, tb}, 1 << 30, 2, Wish{Goal: GoalMirror}, RefuseNothing, 2, 1},
	} {
		p, err := (&Creator{Run: pretend(c.sizes, c.used, c.copies)}).planWhole(context.Background(), Pool{Name: "films", Layout: c.layout}, "/x", c.wish)
		if err != nil || p.Refuse != c.refuse || p.Then.Disks != c.disks || p.Then.Tolerates != c.dies {
			t.Errorf("%s: %+v %v", name, p, err)
		}
		if p.Now.Disks != len(c.sizes) || p.Used < c.used {
			t.Errorf("%s, now: %+v", name, p)
		}
	}
	if _, err := (&Creator{Run: pretend([]uint64{tb, tb}, 1, 2)}).planWhole(context.Background(), Pool{Layout: mirror}, "/x", Wish{Remove: []int{7}}); err == nil {
		t.Error("a disk that is not there")
	}
}

func TestTitle(t *testing.T) {
	for s, ok := range map[string]bool{"Наші фільми 2": true, "": true, "a\nWhat=/dev/sda": false, "50%": false, strings.Repeat("я", 41): false, "a/b": false} {
		if (ValidTitle(s) == nil) != ok {
			t.Errorf("%q", s)
		}
	}
	dir := t.TempDir()
	p := Paths{Units: dir, Pools: dir + "/pools", Media: dir + "/media", Checks: dir + "/checks"}
	addPool(t, p, "films", "1111-2222")
	c := &Creator{Run: &fakeRun{}, Paths: p}
	for _, title := range []string{"Кіно", "Фільми", ""} {
		if err := c.SetTitle(context.Background(), "films", title); err != nil {
			t.Fatal(err)
		}
		if l := List(p); len(l) != 1 || l[0].Title != title || l[0].UUID != "1111-2222" {
			t.Fatalf("%q: %+v", title, l)
		}
	}
}

func TestChangeNote(t *testing.T) {
	dir := t.TempDir()
	p, x := Paths{Checks: dir + "/checks"}, Pool{UUID: "1111-2222"}
	if LoadChange(p, x) != nil || LoadChange(p, Pool{}) != nil {
		t.Fatal("a change out of nothing")
	}
	if err := saveChange(p, x, &Change{Goal: GoalMirror, Remove: []int{1}, Phase: PhaseRemove}); err != nil {
		t.Fatal(err)
	}
	if ch := LoadChange(p, x); ch == nil || ch.Phase != PhaseRemove || len(ch.Remove) != 1 {
		t.Fatalf("%+v", ch)
	}
	// A file that a power cut has torn is no change.
	if err := os.WriteFile(filepath.Join(p.Checks, "1111-2222.change"), []byte(`{"goal":`), 0o644); err != nil {
		t.Fatal(err)
	}
	if LoadChange(p, x) != nil {
		t.Fatal("torn")
	}
}

// A third disk of 8 GiB in a full mirror: 1.5 GiB that nobody can use is a lot
// there, and nothing on disks of 4 TB.
func TestSpreadEnough(t *testing.T) {
	const gib = 1 << 30
	small := []poolDisk{{Limit: 8 * gib, Alloc: 7 * gib}, {Limit: 8 * gib, Alloc: 7 * gib}, {Limit: 8 * gib, Alloc: 3 * gib}}
	if w, e := wasted(small, 2), enough(small); w <= e {
		t.Errorf("stops with %d wasted, %d allowed", w, e)
	}
	small[2].Alloc, small[0].Alloc = 6*gib, 6*gib
	if w, e := wasted(small, 2), enough(small); w > e {
		t.Errorf("goes on with %d wasted, %d allowed", w, e)
	}
	if e := enough([]poolDisk{{Limit: 4000 * gib}, {Limit: 4000 * gib}}); e != 2*gib {
		t.Errorf("a big pool: %d", e)
	}
}

// The power went right after a person pressed the button: the note is on the
// disk, the unit still has the old layout. With it a repair would make the
// third copy again on two disks.
func TestChangeAfterPowerCut(t *testing.T) {
	p := paths(t)
	p.Checks = t.TempDir()
	addPool(t, p, "mirror", "1a2b")
	f := &fakeRun{}
	c := &Creator{Run: f, Paths: p, Exists: func(string) bool { return true }}
	x := info(p, "mirror")
	if x.Layout != "btrfs raid1/raid1" {
		t.Fatalf("layout %q", x.Layout)
	}
	to := "btrfs raid1c3/raid1c3"
	if err := saveChange(p, x, &Change{Goal: GoalSafe, From: x.Layout, To: to, Phase: PhaseConvert}); err != nil {
		t.Fatal(err)
	}
	if err := c.RunChange(context.Background(), "mirror"); err == nil {
		t.Fatal("changed a pool that is not mounted")
	}
	if got := info(p, "mirror").Layout; got != to {
		t.Fatalf("the unit says %q", got)
	}
	if LoadChange(p, x) == nil {
		t.Fatal("the note is gone")
	}
}
