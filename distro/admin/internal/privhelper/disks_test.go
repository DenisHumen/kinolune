// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/disks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// diskHelper has the disks a and b, and what udev calls them. They are
// /dev/null and /dev/zero: an operation wants a name in /dev that exists.
func diskHelper(t *testing.T) (*Helper, *fakeRunner, *[]notify.Notice) {
	t.Helper()
	h, r, dir := newHelper(t)
	h.Storage = storage.Paths{Units: dir + "/units", Pools: dir + "/pools", Media: dir + "/media", Work: dir + "/work", Checks: dir + "/checks"}
	h.Paths.Disks, h.Paths.DiskLinks = dir+"/disks.json", dir+"/links"
	h.Tasks = &tasks.Store{Dir: dir + "/tasks", Live: dir + "/live"}
	must(t, os.MkdirAll(dir+"/tasks", 0o755))
	must(t, os.MkdirAll(dir+"/live", 0o755))
	var said []notify.Notice
	h.DiskNotices = &snapshots.Notices{Raise: func(n notify.Notice) { said = append(said, n) }, Resolve: func(string) {}}
	for link, dev := range map[string]string{"by-id/wwn-a": "/dev/null", "by-path/pci-1": "/dev/null", "by-id/wwn-b": "/dev/zero", "by-path/pci-2": "/dev/zero"} {
		at := filepath.Join(h.Paths.DiskLinks, link)
		must(t, os.MkdirAll(filepath.Dir(at), 0o755))
		must(t, os.Symlink(dev, at))
	}
	for _, d := range []string{"null", "zero"} {
		r.out["lsblk -d -n -o TYPE /dev/"+d] = "disk\n"
		r.out["lsblk -n -l -o TYPE,FSTYPE,PTTYPE /dev/"+d] = "disk\n"
		r.out["lsblk -J -b -o NAME,PATH,TYPE,SIZE,RO,UUID,LABEL,MOUNTPOINTS /dev/"+d] = `{"blockdevices":[{"name":"` + d + `","path":"/dev/` + d + `","type":"disk","size":4000000000000}]}`
	}
	return h, r, &said
}

func (f *fakeRunner) ran(s string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.ContainsFunc(f.calls, func(c call) bool { return strings.Contains(c.argv, s) })
}

func TestDiskOps(t *testing.T) {
	h, r, _ := diskHelper(t)
	do := func(code string, req Request) {
		t.Helper()
		_, err := h.Handle(t.Context(), req)
		got := ""
		if e, ok := err.(*opError); ok {
			got = e.code
		} else if err != nil {
			t.Fatal(err)
		}
		if got != code {
			t.Errorf("%s: %v, not %q", req.Op, err, code)
		}
	}
	a := []string{"/dev/null"}
	admin := Request{Actor: "anna", ActorPassword: goodPW, Disks: a}

	do(CodeConflict, Request{Op: OpDiskCheck, Disks: a}) // it cannot
	r.out["smartctl -j"] = `{"ata_smart_data":{"capabilities":{"self_tests_supported":true}}}`
	do("", Request{Op: OpDiskCheck, Disks: a, Full: true})
	if !r.ran("check-disk-full by-id/wwn-a") {
		t.Errorf("%v", r.calls)
	}
	do(CodeNotFound, Request{Op: OpDiskCheck, Disks: []string{"/etc/passwd"}})
	do("", Request{Op: OpDiskBlink, Disks: a, Full: true})
	if !r.ran("blink-disk by-id/wwn-a") {
		t.Errorf("%v", r.calls)
	}

	do(CodeDenied, Request{Op: OpDiskErase, Disks: a})
	if r.ran("wipefs") {
		t.Fatal("erased without the password")
	}
	admin.Op = OpDiskErase
	r.out["lsblk -n -l -p -o PATH,TYPE /dev/null"] = "/dev/null disk\n/dev/null1 part\n"
	do("", admin)
	if !r.ran("wipefs -a /dev/null1") || !r.ran("wipefs -a /dev/null") || r.ran("erase-disk") {
		t.Errorf("%v", r.calls)
	}
	admin.Full = true
	do("", admin)
	if !r.ran("erase-disk by-id/wwn-a") {
		t.Errorf("%v", r.calls)
	}
	// A disk in use is never touched, whoever asks.
	used := `{"blockdevices":[{"name":"zero","path":"/dev/zero","type":"disk","size":4000000000000,"children":[{"name":"z1","type":"part","mountpoints":["/var"]}]}]}`
	r.out["lsblk -J -b -o NAME,PATH,TYPE,SIZE,RO,UUID,LABEL,MOUNTPOINTS /dev/zero"] = used
	for _, op := range []string{OpDiskErase, OpDiskSpare} {
		do(CodeConflict, Request{Op: op, Actor: "anna", ActorPassword: goodPW, Disks: []string{"/dev/zero"}, Full: true})
	}
	if r.ran("wipefs -a /dev/zero") || r.ran("by-id/wwn-b") {
		t.Fatal("the disk in use was touched")
	}

	admin.Op = OpDiskSpare
	do("", admin)
	if s, _ := disks.Load(h.Paths.Disks); !slices.Equal(s.Spares, []string{"by-id/wwn-a"}) {
		t.Errorf("%+v", s)
	}
	do("", Request{Op: OpDiskSpare, Disks: a})
	do("", Request{Op: OpDiskBays, Bays: map[string]int{"/dev/null": 1, "/dev/zero": 2}})
	do("", Request{Op: OpDiskBays, Bays: map[string]int{"/dev/null": 2, "/dev/zero": 1}}) // they change places
	do(CodeBadRequest, Request{Op: OpDiskBays, Bays: map[string]int{"/dev/null": 3, "/dev/zero": 3}})
	do(CodeConflict, Request{Op: OpDiskBays, Bays: map[string]int{"/dev/full": 3}})
	if s, _ := disks.Load(h.Paths.Disks); len(s.Spares) != 0 || s.Bays["by-path/pci-1"] != 2 || s.Bays["by-path/pci-2"] != 1 {
		t.Errorf("%+v", s)
	}
	r.out["systemctl is-active kinolune-disk-null.service"] = "active\n"
	admin.Op = OpDiskErase
	do(CodeConflict, admin)
}

// A disk of an old RAID is let go and erased; one of our own storage, or with
// something open on it, is not touched (BUG-972).
func TestEraseOldRAID(t *testing.T) {
	const tree = `{"blockdevices":[{"name":"null","path":"/dev/null","type":"disk","size":4000000000000,"children":[
		{"name":"null1","path":"/dev/null1","type":"part","uuid":"11111111-aaaa-bbbb-cccc-222222222222","label":"oldnas:0","children":[{"name":"md127","path":"/dev/md127","type":"raid1","uuid":"fs","mountpoints":["OPEN"]}]},
		{"name":"null2","path":"/dev/null2","type":"part","uuid":"33333333-aaaa-bbbb-cccc-444444444444","label":"oldnas:1","children":[{"name":"md126","path":"/dev/md126","type":"raid1","children":[{"name":"oldvg-vol","path":"/dev/mapper/oldvg-vol","type":"lvm","mountpoints":[null]}]}]},
		{"name":"null3","path":"/dev/null3","type":"part","uuid":"55555555-aaaa-bbbb-cccc-666666666666","children":[{"name":"md125","path":"/dev/md125","type":"md"}]}]}]}`
	const bare = `{"blockdevices":[{"name":"null","path":"/dev/null","type":"disk","size":4000000000000,"children":[{"name":"null1","path":"/dev/null1","type":"part"}]}]}`
	for name, x := range map[string]struct {
		open, conf string
		erased     bool
	}{
		"foreign":  {"", "ARRAY /dev/md/media metadata=1.2 UUID=aaaaaaaa:bbbbbbbb:cccccccc:dddddddd\n", true},
		"no conf":  {"", "", true},
		"ours":     {"", "ARRAY /dev/md/media metadata=1.2 UUID=33333333:aaaabbbb:cccc4444:44444444\n", false},
		"has open": {"/mnt", "", false},
	} {
		t.Run(name, func(t *testing.T) {
			h, r, _ := diskHelper(t)
			h.Storage.MDConf = filepath.Join(t.TempDir(), "mdadm.conf")
			if x.conf != "" {
				must(t, os.WriteFile(h.Storage.MDConf, []byte(x.conf), 0o644))
			}
			h.Run = &untilStopped{fakeRunner: r, held: strings.Replace(tree, "OPEN", x.open, 1), bare: bare}
			_, err := h.Handle(t.Context(), Request{Op: OpDiskErase, Actor: "anna", ActorPassword: goodPW, Disks: []string{"/dev/null"}})
			if x.erased {
				must(t, err)
				var got []string
				for _, a := range r.argvs() {
					if strings.HasPrefix(a, "mdadm") || strings.HasPrefix(a, "dmsetup") || strings.HasPrefix(a, "wipefs") {
						got = append(got, a)
					}
				}
				if want := "mdadm --stop /dev/md127; dmsetup remove --retry oldvg-vol; mdadm --stop /dev/md126; mdadm --stop /dev/md125; wipefs -a /dev/null"; strings.Join(got, "; ") != want {
					t.Errorf("%q", got)
				}
			} else if e, ok := err.(*opError); !ok || e.code != CodeConflict || r.ran("wipefs") || r.ran("--stop") || r.ran("dmsetup") {
				t.Errorf("%v: %v", err, r.argvs())
			}
		})
	}
}

// untilStopped: lsblk shows the arrays on /dev/null until all of them are stopped.
type untilStopped struct {
	*fakeRunner
	held, bare string
}

func (u *untilStopped) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	out, err := u.fakeRunner.Run(ctx, stdin, name, args...)
	if name == "lsblk" && args[0] == "-J" && args[1] == "-b" && args[2] == "-o" {
		if u.ran("--stop /dev/md125") {
			return u.bare, nil
		}
		return u.held, nil
	}
	return out, err
}

// The spare disk waits ten minutes, and is not taken when it is too small or
// has anything on it.
func TestRepairWaits(t *testing.T) {
	h, r, said := diskHelper(t)
	must(t, os.MkdirAll(h.Storage.Units, 0o755))
	where := filepath.Join(h.Storage.Pools, "mirror")
	unit := strings.ReplaceAll(strings.Trim(where, "/"), "/", "-") + ".mount"
	must(t, os.WriteFile(filepath.Join(h.Storage.Units, unit), []byte("[Unit]\nDescription=Kinolune pool mirror (btrfs raid1/raid1)\n[Mount]\nWhat=/dev/disk/by-uuid/abc\nWhere="+where+"\n"), 0o644))
	r.out["btrfs filesystem show"] = "Label: 'kinolune-mirror'  uuid: abc\n\tTotal devices 2 FS bytes used 1.00MiB\n\tdevid    1 size 8.00GiB used 1.53GiB path /dev/full\n\tdevid    2 size 8.00GiB used 1.53GiB path <missing disk> MISSING\n"
	r.out["lsblk -J -b -d -o SIZE /dev/full"] = `{"blockdevices":[{"size":4000000000000}]}`
	must(t, h.diskSettings(func(s *disks.Settings) error { s.SetSpare("by-id/wwn-a", true); return nil }))
	now := time.Now()
	h.Now = func() time.Time { return now }
	tick := func(later time.Duration) { now = now.Add(later); _ = h.Repair(t.Context()) }
	tried := func() bool { return len(*said) > 0 }

	tick(0)
	tick(5 * time.Minute)
	if tried() {
		t.Fatal("too early")
	}
	small, blank := "lsblk -J -b -o NAME,PATH,TYPE,SIZE,RO,UUID,LABEL,MOUNTPOINTS /dev/null", "lsblk -n -l -o TYPE,FSTYPE,PTTYPE /dev/null"
	big := r.out[small]
	r.out[small] = strings.Replace(big, "4000000000000", "3000000000000", 1)
	tick(6 * time.Minute)
	r.out[small] = big
	r.out[blank] = "disk ext4\n"
	tick(time.Minute)
	if tried() {
		t.Fatal("a disk that does not fit was taken")
	}
	r.out[blank] = "disk\n"
	r.fail["systemd-run"] = true
	tick(time.Minute)
	if !tried() || (*said)[0].Code != notify.CodeSpareFailed || (*said)[0].Params["pool"] == "" {
		t.Fatalf("%+v\n%v", *said, r.calls)
	}
	if s, _ := disks.Load(h.Paths.Disks); len(s.Spares) != 0 {
		t.Error("it would be tried for ever")
	}
	if all, _ := h.Tasks.List(); len(all) != 1 || all[0].Kind != "pool_replace" || all[0].State != tasks.Failed {
		t.Errorf("%+v", all)
	}
}

// loopRun lets loop devices pass for disks.
type loopRun struct{ ExecRunner }

func (l loopRun) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	out, err := l.ExecRunner.Run(ctx, stdin, name, args...)
	if name == "lsblk" {
		out = strings.ReplaceAll(out, "loop ", "disk ")
		out = strings.ReplaceAll(out, `"type":"loop"`, `"type":"disk"`)
		out = strings.ReplaceAll(out, `"type": "loop"`, `"type": "disk"`)
		if strings.TrimSpace(out) == "loop" {
			out = "disk\n"
		}
	}
	return out, err
}

// TestRepairOnRealBtrfs: distro/admin/tests/spare-container.sh runs it.
// ALPHA_SPARE_TEST: "<folder with the pools and units> <disk>".
func TestRepairOnRealBtrfs(t *testing.T) {
	env := strings.Fields(os.Getenv("ALPHA_SPARE_TEST"))
	if len(env) != 2 {
		t.Skip("ALPHA_SPARE_TEST is not set")
	}
	dir := env[0]
	h, _, said := diskHelper(t)
	h.Run = loopRun{}
	h.Storage = storage.Paths{Units: dir + "/units", Pools: dir + "/pools", Media: dir + "/media", Checks: dir + "/checks", Work: t.TempDir()}
	link := filepath.Join(h.Paths.DiskLinks, "by-id/wwn-spare")
	must(t, os.Symlink(env[1], link))
	if _, err := h.Handle(t.Context(), Request{Op: OpDiskSpare, Full: true, Disks: []string{env[1]}, Actor: "anna", ActorPassword: goodPW}); err != nil {
		t.Fatal(err)
	}
	must(t, h.Repair(t.Context()))
	if len(*said) != 0 {
		t.Fatal("at once")
	}
	h.Now = func() time.Time { return time.Now().Add(spareWait + time.Second) }
	must(t, h.Repair(t.Context()))
	if len(*said) != 1 || (*said)[0].Code != notify.CodeSpareUsed {
		t.Fatalf("%+v", *said)
	}
}
