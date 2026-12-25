// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeRun records commands and answers the few that print something.
type fakeRun struct {
	calls []string
	lsblk map[string]string
	// out: answers by command prefix ("btrfs filesystem show").
	out map[string]string
}

func (f *fakeRun) Run(_ context.Context, _ string, name string, args ...string) (string, error) {
	cmd := name + " " + strings.Join(args, " ")
	f.calls = append(f.calls, cmd)
	for prefix, answer := range f.out {
		if strings.HasPrefix(cmd, prefix) {
			return answer, nil
		}
	}
	switch {
	case name == "lsblk":
		return f.lsblk[args[len(args)-1]], nil
	case name == "blkid":
		return "1111-2222\n", nil
	case name == "mdadm" && args[0] == "--detail":
		// As mdadm prints it while a new RAID 5 syncs for the first time.
		return "ARRAY /dev/md/media metadata=1.2 spares=1 UUID=aa:bb:cc:dd\n", nil
	}
	return "", nil
}

func paths(t *testing.T) Paths {
	d := t.TempDir()
	p := Paths{Units: d + "/units", Pools: d + "/pools", Media: d + "/media", MDConf: d + "/mdadm.conf", Work: d + "/work"}
	for _, dir := range []string{p.Units, p.Pools, p.Media} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return p
}

func TestCreateRAID5(t *testing.T) {
	p := paths(t)
	f := &fakeRun{}
	c := &Creator{Run: f, Paths: p}
	disks := []Disk{{"/dev/vdb", gib(8)}, {"/dev/vdc", gib(8)}, {"/dev/vdd", gib(8)}}
	plan, err := c.Create(context.Background(), "media", GoalBalanced, disks)
	if err != nil {
		t.Fatal(err)
	}
	if plan.Layout.MDLevel != "raid5" || plan.Capacity != gib(16) {
		t.Fatalf("%+v", plan)
	}
	want := []string{
		"wipefs -a /dev/vdb", "wipefs -a /dev/vdc", "wipefs -a /dev/vdd",
		"mdadm --create /dev/md/media --run --metadata=1.2 --name=media --level=5 --raid-devices=3 /dev/vdb /dev/vdc /dev/vdd",
		"mkfs.btrfs -f -K -L kinolune-media -d single -m dup /dev/md/media",
		"btrfs subvolume create " + filepath.Join(p.Work, "media", "photos"),
	}
	all := strings.Join(f.calls, "\n")
	for _, w := range want {
		if !strings.Contains(all, w) {
			t.Errorf("missing %q in\n%s", w, all)
		}
	}
	// BUG-362: udev looks at the new filesystem before it is mounted by UUID.
	at := -1
	for _, w := range []string{"mkfs.btrfs ", "udevadm trigger --action=change --settle /dev/md/media", "udevadm wait --timeout=30 /dev/disk/by-uuid/1111-2222", "systemctl enable --now"} {
		i := strings.Index(all, w)
		if i <= at {
			t.Errorf("%q missing or too early in\n%s", w, all)
		}
		at = i
	}
	conf, _ := os.ReadFile(p.MDConf)
	if !strings.Contains(string(conf), "PROGRAM /usr/libexec/alpha/alpha-notify-mdadm\nARRAY /dev/md/media metadata=1.2 UUID=aa:bb:cc:dd\n") {
		t.Errorf("mdadm.conf: %q", conf)
	}
	pool := strings.ReplaceAll(strings.Trim(p.Pools, "/"), "/", "-") + "-media.mount"
	unit, err := os.ReadFile(filepath.Join(p.Units, pool))
	if err != nil {
		t.Fatal(err)
	}
	for _, w := range []string{"What=/dev/disk/by-uuid/1111-2222", "Options=subvolid=5,compress=zstd:1,noatime,x-systemd.device-bound=false", "WantedBy=multi-user.target", "mdadm raid5"} {
		if !strings.Contains(string(unit), w) {
			t.Errorf("pool unit lacks %q:\n%s", w, unit)
		}
	}
	media := strings.ReplaceAll(strings.Trim(p.Media, "/"), "/", "-") + "-media.mount"
	unit, _ = os.ReadFile(filepath.Join(p.Units, media))
	if strings.Contains(string(unit), "context=") {
		t.Errorf("context= on a second mount of one superblock fails under SELinux:\n%s", unit)
	}
	if !strings.Contains(all, "chcon system_u:object_r:samba_share_t:s0 "+filepath.Join(p.Work, "media", "media")) {
		t.Errorf("media subvolume not labeled:\n%s", all)
	}
	for _, w := range []string{"subvol=media", "Requires=" + pool, "Where=" + filepath.Join(p.Media, "media")} {
		if !strings.Contains(string(unit), w) {
			t.Errorf("media unit lacks %q:\n%s", w, unit)
		}
	}
	if !strings.Contains(all, "systemctl restart mdmonitor.service") {
		t.Errorf("mdmonitor not restarted:\n%s", all)
	}
	if !strings.Contains(all, "systemctl enable --now "+pool+" "+media) {
		t.Errorf("units not enabled:\n%s", all)
	}
	pools := List(p)
	if len(pools) != 1 || pools[0].Name != "media" || pools[0].Layout != "mdadm raid5, btrfs single/dup" || pools[0].UUID != "1111-2222" {
		t.Fatalf("List: %+v", pools)
	}
	if _, err := c.Create(context.Background(), "media", GoalMirror, disks[:2]); err == nil {
		t.Fatal("a second pool with the same name")
	}
}

func TestCreateMirrorHasNoArray(t *testing.T) {
	f := &fakeRun{}
	c := &Creator{Run: f, Paths: paths(t)}
	if _, err := c.Create(context.Background(), "photos2", GoalMirror, []Disk{{"/dev/sdb", gib(4)}, {"/dev/sdc", gib(4)}}); err != nil {
		t.Fatal(err)
	}
	all := strings.Join(f.calls, "\n")
	if strings.Contains(all, "mdadm") || !strings.Contains(all, "mkfs.btrfs -f -K -L kinolune-photos2 -d raid1 -m raid1 /dev/sdb /dev/sdc") {
		t.Fatalf("%s", all)
	}
}

func TestNames(t *testing.T) {
	for _, ok := range []string{"media", "pool1", "a"} {
		if ValidName(ok) != nil {
			t.Errorf("%q refused", ok)
		}
	}
	for _, bad := range []string{"", "Media", "1pool", "my-pool", "a/b", "../x", "abcdefghijklmnopq"} {
		if ValidName(bad) == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

func TestCheckDisksRefusesBusyOnes(t *testing.T) {
	dir := t.TempDir()
	mk := func(n string) string {
		p := filepath.Join(dir, n)
		_ = os.WriteFile(p, nil, 0o600)
		return p
	}
	// Paths must start with /dev/: the check refuses anything else first.
	if _, err := CheckDisks(context.Background(), &fakeRun{}, []string{mk("sdb")}, nil); err == nil {
		t.Fatal("a path outside /dev accepted")
	}
	free := lsblkDev{Type: "disk", Size: gib(8)}
	if free.busy() {
		t.Fatal("free disk busy")
	}
	mounted := lsblkDev{Type: "disk", Children: []lsblkDev{{Type: "part", MountPoints: []string{"/var/srv/x"}}}}
	inArray := lsblkDev{Type: "disk", Children: []lsblkDev{{Type: "raid5"}}}
	if !mounted.busy() || !inArray.busy() {
		t.Fatal("busy disk not seen")
	}
	member := lsblkDev{Type: "disk", UUID: "pool-uuid"}
	if !member.inPool(map[string]bool{"pool-uuid": true}) || member.inPool(nil) {
		t.Fatal("pool member not seen")
	}
}
