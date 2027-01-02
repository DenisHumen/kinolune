// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

func TestCarryPlan(t *testing.T) {
	now := time.Date(2027, 1, 20, 12, 30, 0, 0, time.Local)
	at := func(days, hour, minute int) time.Time {
		return time.Date(2027, 1, 20-days, hour, minute, 0, 0, time.Local)
	}
	name := func(t time.Time) string { return t.Format("02T15:04") }
	old := []time.Time{at(0, 11, 0), at(1, 10, 0), at(3, 9, 0), at(12, 20, 0), at(12, 8, 0)}
	there := []time.Time{at(0, 11, 1), at(1, 9, 0), at(2, 9, 0), at(15, 9, 0)}
	var got []string
	for _, x := range carryPlan(old, there, DefaultPolicy("shares"), now) {
		s := name(x.at) + "<" + name(x.src)
		if x.made {
			s += " new"
		}
		got = append(got, s)
	}
	want := []string{
		"20T11:01<20T11:00",     // the neighbour of the same hour takes it
		"19T10:00<19T10:00 new", // nothing at or after it in that hour
		"19T09:00<17T09:00",     // as the folder was then, not as it was later
		"18T09:00<17T09:00",     //
		"17T09:00<17T09:00 new", //
		"08T20:00<08T20:00 new", //
		"08T08:00<08T08:00 new", // the 5th is older than all there is of the folder
	}
	if !slices.Equal(got, want) {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

// A shared folder that an administrator moved or removed is no attack; files
// that vanish inside a folder that stays are.
func TestMovedFolderIsNoMassChange(t *testing.T) {
	m := &Manager{Paths: storage.Paths{Pools: t.TempDir()}}
	ts := []time.Time{time.Date(2027, 1, 2, 10, 0, 0, 0, time.UTC), time.Date(2027, 1, 1, 10, 0, 0, 0, time.UTC)}
	now, old := m.PathOf("tank", "shares", ts[0].Format(Layout)), m.PathOf("tank", "shares", ts[1].Format(Layout))
	for _, d := range []string{old + "/moved", old + "/stays", now + "/stays"} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for i := range 30 {
		for _, d := range []string{"moved", "stays"} {
			p := fmt.Sprintf("%s/%s/%d", old, d, i)
			if err := errors.Join(os.WriteFile(p, nil, 0o644), os.Truncate(p, 10<<20)); err != nil {
				t.Fatal(err)
			}
			if d == "stays" {
				if err := os.Link(p, fmt.Sprintf("%s/stays/%d", now, i)); err != nil {
					t.Fatal(err)
				}
			}
		}
	}
	if pa, hit, err := m.massChange(t.Context(), "tank", "shares", ts, time.Time{}); err != nil || hit {
		t.Errorf("a moved folder: %+v %v", pa, err)
	}
	for i := range 25 {
		_ = os.Remove(fmt.Sprintf("%s/stays/%d", now, i))
	}
	if pa, hit, err := m.massChange(t.Context(), "tank", "shares", ts, time.Time{}); err != nil || !hit || pa.Files != 25 {
		t.Errorf("files gone: %+v %v %v", pa, hit, err)
	}
}

// copies makes the snapshots of btrfs of ordinary folders.
type copies struct{}

func (copies) Run(_ context.Context, _, name string, args ...string) (string, error) {
	if name == "btrfs" && args[0] == "subvolume" && args[1] == "snapshot" {
		return "", os.CopyFS(args[len(args)-1], os.DirFS(args[len(args)-2]))
	}
	return "", nil
}

// A small folder is at its new place within the second in which its version was
// made: the version of the new pool must not take the name of the one to carry.
func TestCarryInTheSameSecond(t *testing.T) {
	now := time.Date(2027, 1, 2, 5, 46, 1, 0, time.UTC)
	m := &Manager{Run: copies{}, Paths: storage.Paths{Pools: t.TempDir()}, Dir: t.TempDir(), Now: func() time.Time { return now },
		Usage: func(string) (uint64, uint64, bool) { return 1 << 30, 1 << 29, true }}
	for _, d := range []string{m.PathOf("tank", "shares", now.Format(Layout)) + "/docs", m.Paths.Pools + "/tank/shares/docs", m.Paths.Pools + "/second/shares/docs"} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	last, fresh, err := m.CarryBegin(t.Context(), "tank", "docs", "second")
	if err != nil || last <= now.Format(Layout) || fresh < last {
		t.Fatalf("the version to carry is of %s, the last one is %q, the one of the new pool %q: %v", now.Format(Layout), last, fresh, err)
	}
}
