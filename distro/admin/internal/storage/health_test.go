// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func sysfs(t *testing.T, files map[string]string) string {
	t.Helper()
	root := t.TempDir()
	for p, v := range files {
		full := filepath.Join(root, "md127", "md", p)
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(v+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func TestMDHealth(t *testing.T) {
	ok := sysfs(t, map[string]string{"array_state": "clean", "degraded": "0", "sync_action": "idle",
		"dev-sda/state": "in_sync", "dev-sdb/state": "in_sync", "dev-sdc/state": "in_sync"})
	if h := MDHealth(ok, "md127"); h.State != HealthOK || len(h.Members) != 3 || h.Rebuild != -1 {
		t.Fatalf("clean: %+v", h)
	}
	// A disk pulled out: the kernel drops it, one slot is missing.
	gone := sysfs(t, map[string]string{"array_state": "clean", "degraded": "1", "sync_action": "idle",
		"dev-sda/state": "in_sync", "dev-sdc/state": "in_sync"})
	h := MDHealth(gone, "md127")
	if h.State != HealthDegraded || len(h.Members) != 3 || h.Members[2].State != MemberMissing {
		t.Fatalf("missing: %+v", h)
	}
	failed := sysfs(t, map[string]string{"array_state": "clean", "degraded": "1", "sync_action": "idle",
		"dev-sda/state": "in_sync", "dev-sdb/state": "faulty", "dev-sdc/state": "in_sync"})
	if h := MDHealth(failed, "md127"); h.State != HealthDegraded || len(h.Members) != 3 || h.Members[1].State != MemberFailed {
		t.Fatalf("faulty: %+v", h)
	}
	rebuilding := sysfs(t, map[string]string{"array_state": "clean", "degraded": "1", "sync_action": "recover",
		"sync_completed": "4194304 / 16777216", "dev-sda/state": "in_sync", "dev-sdc/state": "in_sync", "dev-sdd/state": "spare"})
	h = MDHealth(rebuilding, "md127")
	if h.State != HealthRebuilding || h.Rebuild != 0.25 || h.Members[2].State != MemberRebuilding {
		t.Fatalf("rebuilding: %+v", h)
	}
	if h := MDHealth(t.TempDir(), "md127"); h.State != HealthUnknown {
		t.Fatalf("no array: %+v", h)
	}
}

const showTwo = `Label: 'kinolune-mirror'  uuid: 1a2b
	Total devices 2 FS bytes used 1.00MiB
	devid    1 size 8.00GiB used 1.53GiB path /dev/sdd
	devid    2 size 8.00GiB used 1.53GiB path /dev/sde
`

func TestBtrfsHealth(t *testing.T) {
	all := func(string) bool { return true }
	if h := BtrfsHealth(showTwo, "[/dev/sdd].write_io_errs    0\n[/dev/sde].write_io_errs    0\n", "Never started", all); h.State != HealthOK || len(h.Members) != 2 {
		t.Fatalf("ok: %+v", h)
	}
	// The disk is gone from /dev while mounted.
	h := BtrfsHealth(showTwo, "", "Never started", func(p string) bool { return p != "/dev/sde" })
	if h.State != HealthDegraded || h.Members[1].State != MemberMissing || h.Members[1].Devid != 2 {
		t.Fatalf("gone: %+v", h)
	}
	// Mounted degraded at boot: btrfs lists one, says some are missing.
	short := "Label: 'kinolune-mirror'\n\tTotal devices 2 FS bytes used 1.00MiB\n\tdevid    1 size 8.00GiB used 1.53GiB path /dev/sdd\n\t*** Some devices missing\n"
	if h := BtrfsHealth(short, "", "", all); h.State != HealthDegraded || len(h.Members) != 2 {
		t.Fatalf("short: %+v", h)
	}
	marked := strings.Replace(showTwo, "path /dev/sde", "path <missing disk> MISSING", 1)
	if h := BtrfsHealth(marked, "", "", all); h.Members[1].State != MemberMissing {
		t.Fatalf("marked: %+v", h)
	}
	errs := "[/dev/sde].write_io_errs    12\n[/dev/sde].generation_errs 3\n"
	if h := BtrfsHealth(showTwo, errs, "", all); h.Members[1].State != MemberFailed || h.Members[1].Errors != 12 {
		t.Fatalf("errors: %+v", h)
	}
	h = BtrfsHealth(showTwo, "", "Started on 18.Dec 20:00:00, 37.5% done, 0 write errs, 0 uncorr. read errs", all)
	if h.State != HealthRebuilding || h.Rebuild != 0.375 {
		t.Fatalf("replace: %+v", h)
	}
	if h := BtrfsHealth(showTwo, "", "Started on 18.Dec 20:00:00, finished on 18.Dec 20:05:00, 0 write errs, 0 uncorr. read errs", all); h.State != HealthOK {
		t.Fatalf("finished: %+v", h)
	}
}

func TestReplaceBtrfsUsesTheMissingDevid(t *testing.T) {
	f := &fakeRun{}
	f.out = map[string]string{
		"btrfs filesystem show": strings.Replace(showTwo, "path /dev/sde", "path <missing disk> MISSING", 1),
	}
	c := &Creator{Run: f, Paths: paths(t), Exists: func(string) bool { return true }}
	addPool(t, c.Paths, "mirror", "1a2b")
	if err := c.Replace(context.Background(), "mirror", Disk{Path: "/dev/sdf", Size: gib(8)}); err != nil {
		t.Fatal(err)
	}
	all := strings.Join(f.calls, "\n")
	if !strings.Contains(all, "wipefs -a /dev/sdf") || !strings.Contains(all, "btrfs replace start -f 2 /dev/sdf "+filepath.Join(c.Paths.Pools, "mirror")) {
		t.Fatalf("%s", all)
	}
	f2 := &fakeRun{out: map[string]string{"btrfs filesystem show": showTwo}}
	c2 := &Creator{Run: f2, Paths: paths(t), Exists: func(string) bool { return true }}
	if err := c2.Replace(context.Background(), "mirror", Disk{Path: "/dev/sdf"}); err == nil {
		t.Fatal("replaced in a healthy pool")
	}
}

// addPool writes the mount unit List finds the pool by.
func addPool(t *testing.T, p Paths, name, uuid string) {
	t.Helper()
	c := &Creator{Paths: p}
	where := filepath.Join(p.Pools, name)
	unit := mountUnit("Kinolune pool "+name+" (btrfs raid1/raid1)", "/dev/disk/by-uuid/"+uuid, where, "", "")
	if err := os.WriteFile(c.unitPath(where), []byte(unit), 0o644); err != nil {
		t.Fatal(err)
	}
}

// lostDisk answers `btrfs filesystem show` as btrfs-progs 6.19 does for a
// mirror without its first disk: unmounted, the missing devid is not listed.
type lostDisk struct {
	fakeRun
	mounted bool
}

func (l *lostDisk) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	if name == "mount" {
		l.mounted = true
	}
	if name == "btrfs" && args[0] == "filesystem" {
		first := ""
		last := "\t*** Some devices missing\n"
		if l.mounted {
			first, last = "\tdevid    1 size 0 used 0 path  MISSING\n", ""
		}
		return "Label: 'kinolune-mirror'  uuid: 1a2b\n\tTotal devices 2 FS bytes used 160.00KiB\n" + first +
			"\tdevid    2 size 8.00GiB used 1.53GiB path /dev/sdf\n" + last, nil
	}
	return l.fakeRun.Run(ctx, stdin, name, args...)
}

// BUG-358: the pool did not come up without its disk; it is mounted degraded
// first, and only then btrfs tells which devid to replace.
func TestReplaceMountsThePoolDegradedFirst(t *testing.T) {
	f := &lostDisk{}
	c := &Creator{Run: f, Paths: paths(t), Exists: func(p string) bool { return strings.HasPrefix(p, "/dev/") }}
	addPool(t, c.Paths, "mirror", "1a2b")
	if err := c.Replace(context.Background(), "mirror", Disk{Path: "/dev/sdg", Size: gib(8)}); err != nil {
		t.Fatal(err)
	}
	mnt := filepath.Join(c.Paths.Pools, "mirror")
	all := strings.Join(f.calls, "\n")
	mount := strings.Index(all, "mount -o degraded,subvolid=5,compress=zstd:1,noatime UUID=1a2b "+mnt)
	replace := strings.Index(all, "btrfs replace start -f 1 /dev/sdg "+mnt)
	if mount < 0 || replace < mount {
		t.Fatalf("%s", all)
	}
}
