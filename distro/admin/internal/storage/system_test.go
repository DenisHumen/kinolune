// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"errors"
	"strings"
	"testing"
)

func TestSystemDiskPool(t *testing.T) {
	ctx := context.Background()
	for _, encrypted := range []bool{false, true} {
		p, f := paths(t), &fakeRun{}
		c := &Creator{Run: f, Paths: p, Exists: func(string) bool { return true }}
		made, err := c.AdoptSystem(ctx, "1111-2222", "media", encrypted)
		if err != nil || !made {
			t.Fatal(made, err)
		}
		all := strings.Join(f.calls, "\n")
		for _, never := range []string{"wipefs", "mkfs", "mdadm"} {
			if strings.Contains(all, never) {
				t.Errorf("%s on the system disk:\n%s", never, all)
			}
		}
		for _, want := range []string{"mount -o subvolid=5 /dev/disk/by-uuid/1111-2222", "btrfs subvolume create", "systemctl enable --now"} {
			if !strings.Contains(all, want) {
				t.Errorf("no %q in\n%s", want, all)
			}
		}
		l := List(p)
		if len(l) != 1 || l[0].Name != "media" || !l[0].System || l[0].Encrypted != encrypted || GoalOf(l[0].Layout) != GoalMaxSpace {
			t.Fatalf("%+v", l)
		}
		// The next start, and after a new title.
		if err := c.SetTitle(ctx, "media", "Дом"); err != nil {
			t.Fatal(err)
		}
		n := len(f.calls)
		if made, err := c.AdoptSystem(ctx, "1111-2222", "media", encrypted); made || err != nil || len(f.calls) != n {
			t.Errorf("made again: %v %v %v", made, err, f.calls[n:])
		}
		if l = List(p); !l[0].System || l[0].Title != "Дом" {
			t.Errorf("%+v", l)
		}
		var refused *RefusedError
		for _, erase := range []bool{false, true} {
			if err := c.TakeOff(ctx, "media", erase); !errors.As(err, &refused) || refused.Code != RefuseSystem {
				t.Errorf("taken off, erase %v: %v", erase, err)
			}
		}
		_, err = c.newDisk(ctx, l[0], Disk{Path: "/dev/vdb"})
		if open := errors.As(err, &refused) && refused.Code == RefuseSystemOpen; open != encrypted {
			t.Errorf("a new disk, encrypted %v: %v", encrypted, err)
		}
		if _, err := c.AdoptSystem(ctx, "3333-4444", "media", false); err == nil {
			t.Error("two storages with one name")
		}
	}
}
