// SPDX-License-Identifier: MPL-2.0

//go:build unix

package storage

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestTheOptionFollowsTheNameOfTheDisk(t *testing.T) {
	dir := t.TempDir()
	mountinfoFile, utabFile = filepath.Join(dir, "mountinfo"), filepath.Join(dir, "utab")
	settle = 20 * time.Millisecond
	t.Cleanup(func() {
		mountinfoFile, utabFile, settle = "/proc/self/mountinfo", "/run/mount/utab", 500*time.Millisecond
	})
	p := paths(t)
	addPool(t, p, "mirror", "1a2b")
	pool, media := filepath.Join(p.Pools, "mirror"), filepath.Join(p.Media, "mirror")
	write := func(f, s string) {
		if err := os.WriteFile(f, []byte(s), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	// The kernel says sdg now; utab still has the lost sde, and nothing about the versions.
	write(mountinfoFile, "30 1 0:40 / "+pool+" rw,noatime shared:1 - btrfs /dev/sdg rw\n"+
		"31 1 0:40 /media "+media+" rw,noatime shared:2 - btrfs /dev/sdg rw\n"+
		"32 31 0:40 /snapshots/media "+media+"/.snapshots ro,noatime shared:3 - btrfs /dev/sdg rw\n"+
		"33 1 0:50 / /mnt/usb rw - btrfs /dev/sdz rw\n")
	write(utabFile, "SRC=/dev/sde TARGET="+pool+" ROOT=/ OPTS="+notBound+"\n"+
		"SRC=/dev/sdz TARGET=/mnt/usb ROOT=/ OPTS=uhelper=udisks2\n"+
		"SRC=/dev/sde TARGET="+media+" ROOT=/media OPTS=x-other\n")
	want := "SRC=/dev/sdg TARGET=" + pool + " ROOT=/ OPTS=" + notBound + "\n" +
		"SRC=/dev/sdz TARGET=/mnt/usb ROOT=/ OPTS=uhelper=udisks2\n" +
		"SRC=/dev/sdg TARGET=" + media + " ROOT=/media OPTS=x-other," + notBound + "\n" +
		"SRC=/dev/sdg TARGET=" + media + "/.snapshots ROOT=/snapshots/media OPTS=" + notBound + "\n"
	f := &fakeRun{}
	for range 2 { // the second time there is nothing to do
		if err := KeepMounted(context.Background(), f, p, true); err != nil {
			t.Fatal(err)
		}
		if got, _ := os.ReadFile(utabFile); string(got) != want {
			t.Fatalf("got:\n%s\nwant:\n%s", got, want)
		}
	}
	all := strings.Join(f.calls, "\n")
	for _, d := range []string{p.Pools, p.Media} {
		if !strings.Contains(all, "kinolune-mounts "+d+" mirror") {
			t.Errorf("%s stays writable: %s", d, all)
		}
	}
	// Not mounted: nothing to say about it, and no file is made.
	write(mountinfoFile, "33 1 0:50 / /mnt/usb rw - btrfs /dev/sdz rw\n")
	_ = os.Remove(utabFile)
	if err := KeepMounted(context.Background(), f, p, true); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(utabFile); err == nil {
		t.Error("utab was made for nothing")
	}
	// One that is mounted while this runs is seen as well.
	late := time.AfterFunc(10*time.Millisecond, func() {
		write(mountinfoFile, "30 1 0:40 / "+pool+" rw,noatime shared:1 - btrfs /dev/sdg rw\n")
	})
	defer late.Stop()
	if err := KeepMounted(context.Background(), f, p, true); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(utabFile); !strings.Contains(string(got), "TARGET="+pool+" ") {
		t.Errorf("a mount that came later: %q", got)
	}
}
