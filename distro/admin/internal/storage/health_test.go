// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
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
	// The new disk is in, but nothing fills it: no word about a rebuild.
	idle := sysfs(t, map[string]string{"array_state": "clean", "degraded": "1", "sync_action": "idle",
		"dev-sda/state": "in_sync", "dev-sdc/state": "in_sync", "dev-sdd/state": "spare"})
	if h := MDHealth(idle, "md127"); h.State != HealthDegraded || h.Members[2].State != MemberSpare {
		t.Fatalf("idle: %+v", h)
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

// BUG-396: "rebuilding" only while something rebuilds. The texts are those of
// btrfs-progs 7.1 on a mirror whose second disk is gone.
func TestBtrfsHealthOfACutOffReplacement(t *testing.T) {
	all := func(string) bool { return true }
	missing := strings.Replace(showTwo, "path /dev/sde", "path <missing disk> MISSING", 1)
	for _, was := range []string{
		"Started on 25.Dec 19:20:11, canceled on 25.Dec 19:20:12 at 0.0%, 0 write errs, 0 uncorr. read errs",
		"Started on 25.Dec 19:20:11, suspended on 25.Dec 19:20:12 at 41.3%, 0 write errs, 0 uncorr. read errs",
	} {
		if h := BtrfsHealth(missing, "", was, all); h.State != HealthDegraded || !h.Interrupted || h.Rebuild != -1 {
			t.Errorf("%s: %+v", was, h)
		}
		// The pool is whole again: what was cut off once is history.
		if h := BtrfsHealth(showTwo, "", was, all); h.State != HealthOK || h.Interrupted {
			t.Errorf("whole, %s: %+v", was, h)
		}
	}
	// While it runs the new disk is devid 0, twice.
	running := strings.Replace(missing, "Total devices 2", "Total devices 4", 1) + "\tdevid    0 size 8.00GiB used 1.29GiB path /dev/sdg\n\tdevid    0 size 0 used 0 path  MISSING\n"
	h := BtrfsHealth(running, "", "12.5% done, 0 write errs, 0 uncorr. read errs", all)
	states := map[string]int{}
	for _, m := range h.Members {
		states[m.State]++
	}
	if h.State != HealthRebuilding || h.Rebuild != 0.125 || h.Interrupted ||
		len(h.Members) != 3 || states[MemberOK] != 1 || states[MemberMissing] != 1 || states[MemberRebuilding] != 1 {
		t.Errorf("running: %+v", h)
	}
}

// As btrfs-progs 7.1 prints it for a mirror whose disk was replaced after
// files had been written without it: all disks are there, a part has no pair.
const dfOneCopy = `Data, single: total=532.00MiB, used=162.55MiB
Data, RAID1: total=360.00MiB, used=337.45MiB
System, single: total=32.00MiB, used=16.00KiB
System, RAID1: total=8.00MiB, used=0.00B
Metadata, single: total=128.00MiB, used=0.00B
Metadata, RAID1: total=120.00MiB, used=736.00KiB
GlobalReserve, single: total=5.75MiB, used=0.00B
`

const dfMirror = `Data, RAID1: total=763.00MiB, used=500.00MiB
System, RAID1: total=8.00MiB, used=16.00KiB
Metadata, RAID1: total=140.00MiB, used=800.00KiB
GlobalReserve, single: total=5.75MiB, used=0.00B
`

func TestAPoolWithOneCopyIsNotWhole(t *testing.T) {
	for _, tc := range []struct {
		df, layout string
		want       bool
	}{
		{dfMirror, "btrfs raid1/raid1", true},
		{dfOneCopy, "btrfs raid1/raid1", false},
		{"System, single: total=32.00MiB, used=16.00KiB\n", "btrfs raid1/raid1", false}, // enough to lose the pool
		{"Data, RAID1: total=1.00GiB, used=1.00MiB\n", "btrfs raid1c3/raid1c3", false},
		{"Data, single: total=8.00MiB, used=0.00B\nMetadata, RAID1: total=1.00GiB, used=1.00MiB\n", "btrfs single/raid1", true},
		{"Data, single: total=0.00B, used=0.00B\n" + dfMirror, "btrfs raid1/raid1", true},
		{dfOneCopy, "mdadm raid5, btrfs single/dup", true}, // md keeps the copies there
	} {
		if got := inLayout(tc.df, tc.layout); got != tc.want {
			t.Errorf("%s: %v\n%s", tc.layout, got, tc.df)
		}
	}
	h := Health{State: HealthOK, Rebuild: -1}
	h.oneCopy("No balance found on '/var/srv/pools/mirror'")
	if h.State != HealthDegraded || !h.OneCopy || h.Rebuild != -1 {
		t.Errorf("nothing runs: %+v", h)
	}
	h = Health{State: HealthOK, Rebuild: -1}
	h.oneCopy("Balance on '/var/srv/pools/mirror' is running\n3 out of about 11 chunks balanced (4 considered),  75% left\n")
	if h.State != HealthRebuilding || !h.OneCopy || h.Rebuild != 0.25 {
		t.Errorf("running: %+v", h)
	}
	h = Health{State: HealthDegraded, Rebuild: -1}
	h.oneCopy("")
	if h.OneCopy {
		t.Error("a missing disk comes first")
	}
}

func TestMirrorRunsInItsOwnUnit(t *testing.T) {
	f := &fakeRun{}
	p := paths(t)
	addPool(t, p, "mirror", "1a2b")
	if err := Mirror(context.Background(), f, p, "mirror"); err != nil {
		t.Fatal(err)
	}
	all := strings.Join(f.calls, "\n")
	if !strings.Contains(all, "systemd-run --unit=kinolune-mirror-mirror.service") ||
		!strings.Contains(all, "--expand-environment=no") ||
		!strings.HasSuffix(all, poolScript+" kinolune-pool "+filepath.Join(p.Pools, "mirror")+" 1a2b raid1 raid1") {
		t.Fatal(all)
	}
}

// fullRun is a pool in which btrfs finds no room.
type fullRun struct{ fakeRun }

func (f *fullRun) Run(ctx context.Context, in, name string, args ...string) (string, error) {
	_, _ = f.fakeRun.Run(ctx, in, name, args...)
	return "ERROR: unable to resize\nno room\n", errors.New("exit status 28")
}

func TestReserve(t *testing.T) {
	p := paths(t)
	addPool(t, p, "mirror", "1a2b")
	f := &fullRun{}
	if err := Reserve(context.Background(), f, p, "mirror"); !errors.Is(err, ErrNoReserve) {
		t.Errorf("%v", err)
	}
	if len(f.calls) != 1 || !strings.HasSuffix(f.calls[0], " "+filepath.Join(p.Pools, "mirror")+" 1a2b raid1") {
		t.Errorf("%q", f.calls)
	}
	f.calls = nil
	if err := Reserve(context.Background(), f, p, "other"); err != nil || f.calls != nil {
		t.Errorf("not a mirror: %v %q", err, f.calls)
	}
}

// replaceRun plays btrfs and systemd: status answers from a list, the last
// one repeats.
type replaceRun struct {
	fakeRun
	status []string
	unit   string // ActiveState
	exit   string // ExecMainStatus
	noUnit error  // systemd-run fails
}

func (r *replaceRun) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	out, err := r.fakeRun.Run(ctx, stdin, name, args...)
	switch cmd := name + " " + strings.Join(args, " "); {
	case strings.HasPrefix(cmd, "btrfs replace status"):
		s := r.status[0]
		if len(r.status) > 1 {
			r.status = r.status[1:]
		}
		return s, nil
	case strings.HasPrefix(cmd, "systemctl show"):
		return "ActiveState=" + r.unit + "\nExecMainStatus=" + r.exit + "\n", nil
	case strings.HasPrefix(cmd, "systemd-run --unit=kinolune-replace-"):
		return "", r.noUnit
	}
	return out, err
}

func TestReplaceSaysYesOnlyWhenItBegan(t *testing.T) {
	replaceWait, replacePoll = 50*time.Millisecond, time.Millisecond
	t.Cleanup(func() { replaceWait, replacePoll = 20*time.Second, 200*time.Millisecond })
	const never, canceled = "Never started", "Started on 25.Dec 19:20:11, canceled on 25.Dec 19:20:12 at 0.0%, 0 write errs, 0 uncorr. read errs"
	const old = "Started on 01.Dec 10:00:00, finished on 01.Dec 11:00:00, 0 write errs, 0 uncorr. read errs"
	for name, tc := range map[string]struct {
		run replaceRun
		ok  bool
	}{
		"runs":                     {replaceRun{status: []string{never, never, never, "0.1% done, 0 write errs"}, unit: "active"}, true},
		"done before we looked":    {replaceRun{status: []string{old, old, strings.ReplaceAll(old, "01.Dec", "25.Dec")}, unit: "inactive"}, true},
		"cut off at once":          {replaceRun{status: []string{never, never, canceled}, unit: "failed"}, false},
		"refused, asked again":     {replaceRun{status: []string{never, never, canceled, canceled, "0.1% done, 0 write errs"}, unit: "active"}, true},
		"too full":                 {replaceRun{status: []string{never, never, canceled}, unit: "failed", exit: "28"}, false},
		"again after a cut-off":    {replaceRun{status: []string{canceled, canceled, canceled, "0.1% done, 0 write errs"}, unit: "active"}, true},
		"btrfs refuses":            {replaceRun{status: []string{never}, unit: "failed"}, false},
		"systemd refuses":          {replaceRun{status: []string{never}, noUnit: errors.New("exit status 1")}, false},
		"nothing ever begins":      {replaceRun{status: []string{never}, unit: "active"}, false},
		"an old one, nothing more": {replaceRun{status: []string{old}, unit: "inactive"}, false},
	} {
		f := tc.run
		f.out = map[string]string{"btrfs filesystem show": strings.Replace(showTwo, "path /dev/sde", "path <missing disk> MISSING", 1)}
		c := &Creator{Run: &f, Paths: paths(t), Exists: func(string) bool { return true }}
		addPool(t, c.Paths, "mirror", "1a2b")
		err := c.Replace(context.Background(), "mirror", Disk{Path: "/dev/sdg", Size: gib(8)})
		if errors.Is(err, ErrPoolFull) != (tc.run.exit == "28") {
			t.Errorf("%s: too full? %v", name, err)
		}
		if (err == nil) != tc.ok {
			t.Errorf("%s: err = %v", name, err)
		}
		// In a unit of its own, in the foreground there: not a child of this helper.
		if all := strings.Join(f.calls, "\n"); !strings.Contains(all, "systemd-run --unit=kinolune-replace-mirror.service --service-type=exec") ||
			!strings.Contains(all, "--expand-environment=no") || strings.Contains(all, "\nbtrfs replace start") {
			t.Errorf("%s: %s", name, all)
		}
	}
}

func TestReplaceBtrfsUsesTheMissingDevid(t *testing.T) {
	f := &fakeRun{}
	f.out = map[string]string{
		"btrfs filesystem show": strings.Replace(showTwo, "path /dev/sde", "path <missing disk> MISSING", 1),
		"btrfs replace status":  "0.1% done, 0 write errs, 0 uncorr. read errs",
	}
	c := &Creator{Run: f, Paths: paths(t), Exists: func(string) bool { return true }}
	addPool(t, c.Paths, "mirror", "1a2b")
	if err := c.Replace(context.Background(), "mirror", Disk{Path: "/dev/sdf", Size: gib(8)}); err != nil {
		t.Fatal(err)
	}
	all := strings.Join(f.calls, "\n")
	if !strings.Contains(all, "wipefs -a /dev/sdf") || !strings.Contains(all, " kinolune-pool "+filepath.Join(c.Paths.Pools, "mirror")+" 1a2b raid1 raid1 2 /dev/sdf") {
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

// addFolders: the media folder of the pool and its previous versions.
func addFolders(t *testing.T, p Paths, name, uuid string) {
	t.Helper()
	c := &Creator{Paths: p}
	media := filepath.Join(p.Media, name)
	for where, unit := range map[string]string{
		media: mountUnit("media", "/dev/disk/by-uuid/"+uuid, media, "subvol=media,noatime", ""),
		filepath.Join(media, ".snapshots"): "[Mount]\nWhat=" + filepath.Join(p.Pools, name, "snapshots", "media") +
			"\nWhere=" + filepath.Join(media, ".snapshots") + "\nType=none\nOptions=bind,ro\n",
	} {
		if err := os.WriteFile(c.unitPath(where), []byte(unit), 0o644); err != nil {
			t.Fatal(err)
		}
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
		return "", errors.New("mounted where only this helper sees it") // BUG-396
	}
	if name == "systemd-run" && strings.Contains(strings.Join(args, " "), " mount -o degraded") {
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
	f.out = map[string]string{"btrfs replace status": "0.1% done, 0 write errs, 0 uncorr. read errs"}
	c := &Creator{Run: f, Paths: paths(t), Exists: func(p string) bool { return strings.HasPrefix(p, "/dev/") }}
	addPool(t, c.Paths, "mirror", "1a2b")
	addFolders(t, c.Paths, "mirror", "1a2b")
	if err := c.Replace(context.Background(), "mirror", Disk{Path: "/dev/sdg", Size: gib(8)}); err != nil {
		t.Fatal(err)
	}
	mnt := filepath.Join(c.Paths.Pools, "mirror")
	all := strings.Join(f.calls, "\n")
	mount := strings.Index(all, "mount -o degraded,subvolid=5,compress=zstd:1,noatime,x-systemd.device-bound=no /dev/sdf "+mnt)
	replace := strings.Index(all, " kinolune-pool "+mnt+" 1a2b raid1 raid1 1 /dev/sdg")
	media := strings.Index(all, " mount -o subvol=media,noatime UUID=1a2b "+filepath.Join(c.Paths.Media, "mirror")+"\n")
	versions := strings.Index(all, " mount -o bind,ro "+mnt+"/snapshots/media "+filepath.Join(c.Paths.Media, "mirror", ".snapshots")+"\n")
	if mount < 0 || media < mount || versions < media || replace < versions || strings.Contains(all, "systemctl start") {
		t.Fatalf("%s", all)
	}
}

// probes answers like a machine and counts what reads the disks themselves.
type probes struct {
	fakeRun
	disks string
}

func (p *probes) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	cmd := name + " " + strings.Join(args, " ")
	if name == "blkid" {
		p.calls = append(p.calls, cmd)
		return "/dev/sdb\n/dev/sdc\n/dev/sdd\n", nil
	}
	if strings.HasPrefix(cmd, "lsblk") && strings.Contains(cmd, "UUID") {
		p.calls = append(p.calls, cmd)
		return p.disks, nil
	}
	return p.fakeRun.Run(ctx, stdin, name, args...)
}

// BUG-874: the check every 5 minutes must let the disks sleep. What udev
// knows is enough to find a replaced disk.
func TestReplacedDisksAreFoundWithoutReadingDisks(t *testing.T) {
	f := &probes{disks: `PATH="/dev/sda" UUID=""
PATH="/dev/sda3" UUID="9f9f"
PATH="/dev/sdb" UUID="1a2b"
PATH="/dev/sdc" UUID="1a2b"
PATH="/dev/sdd" UUID="1a2b"
PATH="/dev/sdd" UUID="1a2b"
`}
	f.lsblk = map[string]string{"/dev/sdd": `MODEL="Old disk" SERIAL="S1" SIZE="8000"`}
	old := oldDisks(context.Background(), f, "1a2b", []Member{{Device: "/dev/sdb"}, {Device: "/dev/sdc"}})
	if len(old) != 1 || old[0] != (OldDisk{Device: "/dev/sdd", Model: "Old disk", Serial: "S1", Size: 8000}) {
		t.Errorf("replaced disks: %+v", old)
	}
	if all := strings.Join(f.calls, "\n"); strings.Contains(all, "blkid") {
		t.Errorf("the disks are read:\n%s", all)
	}
}
