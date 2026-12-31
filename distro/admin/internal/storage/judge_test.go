// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"testing"
)

// As btrfs-progs 7.1 prints them for a pool whose replacement was cut off by a
// restart, after which the disk that had dropped out was there again.
const superOut = `superblock: bytenr=65536, device=/dev/sdc
---------------------------------------------------------
csum			0x5a1f2c33 [match]
magic			_BHRfS_M [match]
fsid			883e6f37-21af-4df5-bb95-a2816216a869
metadata_uuid		00000000-0000-0000-0000-000000000000
generation		2775
log_root		0
num_devices		2
cache_generation	0
dev_item.uuid		8f236d67-4f73-423d-b4e2-875f7976b320
dev_item.fsid		883e6f37-21af-4df5-bb95-a2816216a869 [match]
dev_item.devid		1
dev_item.generation	0
`

const treeOut = `	item 0 key (DEV_STATS PERSISTENT_ITEM 0) itemoff 16243 itemsize 40
		persistent item objectid DEV_STATS offset 0
		device stats
		write_errs 0 read_errs 0 flush_errs 0 corruption_errs 0 generation 0
	item 1 key (DEV_STATS PERSISTENT_ITEM 1) itemoff 16203 itemsize 40
		persistent item objectid DEV_STATS offset 1
		device stats
		write_errs 0 read_errs 0 flush_errs 0 corruption_errs 0 generation 0
	item 2 key (DEV_STATS PERSISTENT_ITEM 2) itemoff 16163 itemsize 40
		persistent item objectid DEV_STATS offset 2
		device stats
		write_errs 45746 read_errs 45830 flush_errs 0 corruption_errs 0 generation 0
	item 3 key (0 DEV_REPLACE 0) itemoff 16091 itemsize 72
		src devid 2 cursor left 1351614464 cursor right 1351614464 mode ALWAYS
		state STARTED write errors 0 uncorrectable read errors 0
`

func TestDisksSpeakForThemselves(t *testing.T) {
	m, ok := parseSuper("/dev/sdc", "883e6f37-21af-4df5-bb95-a2816216a869", superOut)
	if !ok || m != (member{Dev: "/dev/sdc", Devid: 1, Gen: 2775, Total: 2}) {
		t.Fatalf("%+v %v", m, ok)
	}
	if _, ok := parseSuper("/dev/sdc", "another", superOut); ok {
		t.Error("the disk of another filesystem")
	}
	if _, ok := parseSuper("/dev/sda", "883e6f37-21af-4df5-bb95-a2816216a869", "ERROR: bad magic on superblock on /dev/sda at 65536"); ok {
		t.Error("a disk without btrfs")
	}
	h := parseHistory(treeOut)
	if h.ReplaceFrom != 2 || !h.Errors[2] || h.Errors[1] || h.Errors[0] {
		t.Fatalf("%+v", h)
	}
}

func TestJudge(t *testing.T) {
	a, b := member{"/dev/sda", 1, 100, 2, false}, member{"/dev/sdb", 2, 100, 2, false}
	older := func(m member, dev string, gen uint64) member { m.Dev, m.Gen = dev, gen; return m }
	none := history{}
	for name, tc := range map[string]struct {
		disks []member
		h     history
		want  verdict
	}{
		"whole": {[]member{a, b}, none, verdict{Mount: "/dev/sda"}},
		"the replaced disk is still in the machine": {[]member{older(a, "/dev/sdc", 60), a, b}, none,
			verdict{Mount: "/dev/sda", Old: []string{"/dev/sdc"}}},
		"whatever the order": {[]member{b, a, older(a, "/dev/sdc", 60)}, none,
			verdict{Mount: "/dev/sdb", Old: []string{"/dev/sdc"}}},
		"a disk is missing": {[]member{b}, none, verdict{Problem: ProblemMissing, One: true, Mount: "/dev/sdb"}},
		"a disk is missing after a power cut": {[]member{{"/dev/sdb", 2, 100, 2, true}}, none,
			verdict{Problem: ProblemMissing, One: true, Mount: "/dev/sdb", Write: true}},
		"two disks are missing": {[]member{{"/dev/sdb", 2, 100, 3, false}}, none, verdict{Problem: ProblemMissing}},
		"one is missing, another is older": {[]member{{"/dev/sda", 1, 100, 3, false}, {"/dev/sdb", 2, 99, 3, false}}, none,
			verdict{Problem: ProblemMissing}},
		"came back, the pool had written without it": {[]member{a, older(b, "/dev/sdb", 90)}, history{Alone: 91},
			verdict{Mount: "/dev/sda", Check: true}},
		"came back older than it was when it went": {[]member{a, older(b, "/dev/sdb", 90)}, history{Alone: 92},
			verdict{Problem: ProblemAge}},
		"a disk is missing, its predecessor is there": {[]member{older(a, "/dev/sdc", 60), b}, none,
			verdict{Problem: ProblemAge}},
		"two claim to be the same": {[]member{a, older(a, "/dev/sdc", 100), b}, none, verdict{Problem: ProblemTwoSame}},
		"a power cut":              {[]member{a, older(b, "/dev/sdb", 99)}, none, verdict{Mount: "/dev/sda", Check: true}},
		"older without a reason":   {[]member{a, older(b, "/dev/sdb", 90)}, none, verdict{Problem: ProblemAge}},
		"dropped out, came back": {[]member{a, older(b, "/dev/sdb", 90)}, history{Errors: map[int]bool{2: true}},
			verdict{Mount: "/dev/sda", Check: true}},
		"cut off, the new disk is not usable": {[]member{a, older(b, "/dev/sdb", 97)}, history{ReplaceFrom: 2},
			verdict{Mount: "/dev/sda", Check: true, Cancel: true}},
		"cut off, btrfs can go on": {[]member{a, older(b, "/dev/sdb", 97), {"/dev/sdc", 0, 100, 2, false}}, history{ReplaceFrom: 2},
			verdict{Mount: "/dev/sda", Check: true}},
		"cut off, the disk to replace is gone": {[]member{a, {"/dev/sdc", 0, 100, 2, false}}, history{ReplaceFrom: 2},
			verdict{Problem: ProblemMissing}},
		"nothing to read": {nil, none, verdict{Problem: ProblemRefused}},
	} {
		got := judge(tc.disks, tc.h)
		if got.Problem != tc.want.Problem || got.Mount != tc.want.Mount || got.Check != tc.want.Check ||
			got.Cancel != tc.want.Cancel || got.One != tc.want.One || got.Write != tc.want.Write || !slices.Equal(got.Old, tc.want.Old) {
			t.Errorf("%s: %+v, want %+v", name, got, tc.want)
		}
	}
}

// oneMachine answers for the disks that are in a machine.
type oneMachine struct {
	fakeRun
	disks []member
	tree  string
}

func (o *oneMachine) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	switch cmd := name + " " + strings.Join(args, " "); {
	case name == "blkid":
		var out []string
		for _, d := range o.disks {
			out = append(out, d.Dev)
		}
		return strings.Join(out, "\n"), nil
	case strings.HasPrefix(cmd, "btrfs inspect-internal dump-super"):
		for _, d := range o.disks {
			if d.Dev == args[len(args)-1] {
				return fmt.Sprintf("fsid\t\t1a2b\ngeneration\t%d\nlog_root\t%d\nnum_devices\t%d\ndev_item.devid\t%d\n", d.Gen, map[bool]int{true: 30408704}[d.Log], d.Total, d.Devid), nil
			}
		}
	case strings.HasPrefix(cmd, "btrfs inspect-internal dump-tree"):
		return o.tree, nil
	}
	return o.fakeRun.Run(ctx, stdin, name, args...)
}

// A pool that nobody can open is never "ok", whatever its disks say, and what
// is not clear is not mounted.
func TestNotMountedIsNeverOK(t *testing.T) {
	a, b := member{"/dev/sde", 1, 100, 2, false}, member{"/dev/sdf", 2, 100, 2, false}
	at := func(m member, dev string, gen uint64) member { m.Dev, m.Gen = dev, gen; return m }
	for name, tc := range map[string]struct {
		disks   []member
		tree    string
		problem string // what the state says before the system has tried
		mounts  string // the mount it tries, "" none
		check   bool
	}{
		"systemd took the name of a replaced disk": {[]member{at(a, "/dev/sdg", 50), a, b}, "", ProblemRefused, "/dev/sde", false},
		"cut off by a restart":                     {[]member{at(b, "/dev/sdf", 97), a}, treeOut, ProblemRefused, "/dev/sde", true},
		"two claim to be the same":                 {[]member{a, at(a, "/dev/sdg", 100), b}, "", ProblemTwoSame, "", false},
		"older, no reason known":                   {[]member{a, at(b, "/dev/sdf", 50)}, "", ProblemAge, "", false},
		"a disk is not there":                      {[]member{a}, "", ProblemMissing, "degraded,ro,", false},
		"not there after a power cut":              {[]member{{"/dev/sde", 1, 100, 2, true}}, "", ProblemMissing, "degraded,ro,", true},
		"two are not there":                        {[]member{{"/dev/sde", 1, 100, 3, false}}, "", ProblemMissing, "", false},
	} {
		f := &oneMachine{disks: tc.disks, tree: tc.tree}
		f.out = map[string]string{"btrfs filesystem show": showTwo}
		p := paths(t)
		p.Checks = t.TempDir()
		addPool(t, p, "mirror", "1a2b")
		h := Status(context.Background(), f, p, "mirror", func(string) bool { return true })
		if h.State != HealthDown || h.Problem != tc.problem {
			t.Errorf("%s: state %s, problem %s", name, h.State, h.Problem)
		}
		f.calls = nil
		_, _ = bringUp(context.Background(), f, p, info(p, "mirror"))
		all := strings.Join(f.calls, "\n")
		if tc.mounts == "" && strings.Contains(all, "mount ") {
			t.Errorf("%s: mounted: %s", name, all)
		}
		if tc.mounts != "" && !strings.Contains(all, " "+tc.mounts) {
			t.Errorf("%s: not mounted from %s: %s", name, tc.mounts, all)
		}
		if got := markLeft(p); got != tc.check {
			t.Errorf("%s: check wanted: %v", name, got)
		}
		for _, bad := range []string{"wipefs", "device scan --forget", "device remove", "mkfs"} {
			if strings.Contains(all, bad) {
				t.Errorf("%s: %s", name, all)
			}
		}
	}
}

func markLeft(p Paths) bool { return deviceExists(p.checkMark("1a2b")) }
