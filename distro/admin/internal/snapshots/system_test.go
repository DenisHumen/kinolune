// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/btrfslab"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

func TestSystemPoolName(t *testing.T) {
	m := &Manager{Paths: storage.Paths{Pools: t.TempDir()}}
	if err := m.check(SystemPool, UsersSubvolume); err == nil {
		t.Error("a machine without the subvolume has versions of the personal folders")
	}
	if storage.ValidName(SystemPool) == nil {
		t.Error("a pool can have the name of the system disk")
	}
	m.System, m.Usage = t.TempDir(), func(string) (uint64, uint64, bool) { return 1, 1, true }
	if err := m.check(SystemPool, UsersSubvolume); err != nil {
		t.Error(err)
	}
	for _, sv := range []string{"media", "..", ""} {
		if m.check(SystemPool, sv) == nil {
			t.Errorf("%q on the system disk", sv)
		}
	}
}

// The system disk as the installer makes it: /var is the subvolume @var.
// With a part of the disk for files (DIST-077) they go there, and the copies of Macs.
func TestPersonalFoldersBesideTheSystem(t *testing.T) {
	b := btrfslab.New(t, "512M")
	uuid, files := b.AddDisk("512M", "btrfs"), b.AddDisk("512M", "btrfs")
	srv := b.Dir + "/var/srv"
	if err := os.MkdirAll(b.Dir+"/var", 0o755); err != nil {
		t.Fatal(err)
	}
	btrfslab.Must(t, "mount", b.Disks[uuid], b.Dir+"/var")
	t.Cleanup(func() { _ = exec.Command("umount", "-R", b.Dir+"/var").Run() })
	m := &Manager{Run: b, Paths: b.Paths, Dir: b.Dir + "/state", System: srv + "/system", Users: srv + "/users", Disk: b.Disks[files],
		Synced: func() bool { return true }}
	macs := srv + "/timemachine"
	btrfslab.Must(t, "mkdir", "-p", macs, m.Users+"/anna")
	btrfslab.Must(t, "chmod", "0751", macs)
	on := func(dir string) string { return btrfslab.Must(t, "findmnt", "-n", "-v", "-o", "SOURCE", dir) }
	start := func() {
		t.Helper()
		if err := errors.Join(m.MountUsers(context.Background()), m.MountTimeMachine(context.Background(), macs)); err != nil {
			t.Fatal(err)
		}
		if on(m.System) != b.Disks[files] || on(macs) != b.Disks[files] {
			t.Fatalf("on %s and %s, not %s", on(m.System), on(macs), b.Disks[files])
		}
	}
	start()
	if !exists(m.Users+"/anna") || btrfslab.Must(t, "stat", "-c", "%a", macs) != "751" {
		t.Error("a folder is lost or has another mode")
	}
	btrfslab.Must(t, "touch", macs+"/copy")
	btrfslab.Must(t, "umount", m.Users, m.System, macs)
	start()
	if !exists(macs+"/copy") || !exists(m.Users+"/anna") {
		t.Error("lost after a restart")
	}
	// A start without the disk made the folders of people (BUG-866).
	btrfslab.Must(t, "umount", macs)
	btrfslab.Must(t, "mkdir", macs+"/anna")
	start()
	if !exists(macs + "/copy") {
		t.Error("the copies are not back")
	}
	// What an older system has in place is not covered.
	btrfslab.Must(t, "umount", macs)
	btrfslab.Must(t, "touch", macs+"/old")
	if err := m.MountTimeMachine(context.Background(), macs); err != nil || !exists(macs+"/old") {
		t.Error("the older copies are hidden", err)
	}
}

func TestPersonalFoldersOnBtrfs(t *testing.T) {
	b := btrfslab.New(t, "512M")
	uuid := b.AddDisk("512M", "btrfs")
	top, srv := b.Dir+"/top", b.Dir+"/var/srv"
	for _, d := range []string{top, b.Dir + "/var"} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	btrfslab.Must(t, "mount", b.Disks[uuid], top)
	btrfslab.Must(t, "btrfs", "-q", "subvolume", "create", top+"/@var")
	btrfslab.Must(t, "mount", "-o", "subvol=@var", b.Disks[uuid], b.Dir+"/var")
	t.Cleanup(func() {
		_ = exec.Command("umount", "-R", b.Dir+"/var").Run()
		_ = exec.Command("umount", top).Run()
	})
	ctx, now := context.Background(), t0
	m := &Manager{Run: b, Paths: b.Paths, Dir: b.Dir + "/state", System: srv + "/system", Users: srv + "/users",
		Now: func() time.Time { return now }, Synced: func() bool { return true }}
	b.Systemctl = func(args []string) (string, error) {
		if args[len(args)-1] != UsersUnit {
			return "", nil
		}
		switch args[0] {
		case "stop":
			btrfslab.Must(t, "umount", m.Users)
		case "start":
			return "", m.MountUsers(ctx)
		}
		return "", nil
	}
	write := func(p, text string, at time.Time) {
		t.Helper()
		p = filepath.Join(m.Users, p)
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, at, at); err != nil {
			t.Fatal(err)
		}
	}
	read := func(p string) string {
		b, err := os.ReadFile(filepath.Join(m.Users, p))
		if err != nil {
			return "ERR"
		}
		return string(b)
	}
	mount := func() {
		t.Helper()
		if err := m.MountUsers(ctx); err != nil {
			t.Fatal(err)
		}
		if _, _, ok := storage.Usage(m.Users); !ok {
			t.Fatal("the personal folders are not mounted")
		}
	}

	write("anna/letter.txt", "first", now.Add(-time.Hour))
	btrfslab.Must(t, "chown", "-R", "1234:1235", m.Users+"/anna")
	mount()
	if got := btrfslab.Must(t, "stat", "-c", "%u:%g %a", m.Users+"/anna", m.Users+"/anna/letter.txt"); got != "1234:1235 700\n1234:1235 600" || read("anna/letter.txt") != "first" {
		t.Fatalf("moved as %q", got)
	}
	if es, _ := os.ReadDir(top + "/@var/srv/users"); len(es) != 0 {
		t.Fatalf("left in /var: %v", es)
	}
	mount() // nothing to do

	// An hour's version, then the whole state back.
	if err := m.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	ts := m.times(SystemPool, UsersSubvolume)
	if len(ts) != 1 || !slices.ContainsFunc(m.List(), func(s Subvolume) bool { return s.Pool == SystemPool && len(s.Snapshots) == 1 }) {
		t.Fatalf("versions %v, list %+v", ts, m.List())
	}
	now = now.Add(time.Hour)
	write("anna/letter.txt", "second", now)
	saved, err := m.Rollback(ctx, SystemPool, UsersSubvolume, ts[0].Format(Layout))
	if err != nil {
		t.Fatal(err)
	}
	if read("anna/letter.txt") != "first" {
		t.Fatal("not put back where people see it")
	}
	if b, _ := os.ReadFile(m.PathOf(SystemPool, UsersSubvolume, saved) + "/anna/letter.txt"); string(b) != "second" {
		t.Fatalf("the state before is lost: %q", b)
	}

	// An older system, which knows only /var, was started for a while; the
	// move after it was cut off once.
	now = now.Add(time.Hour)
	btrfslab.Must(t, "umount", m.Users)
	btrfslab.Must(t, "umount", m.System)
	write("anna/letter.txt", "old system, older", now.Add(-48*time.Hour))
	write("anna/new.txt", "written there", now)
	write("boris/a.txt", "a new person", now)
	btrfslab.Must(t, "btrfs", "-q", "subvolume", "create", top+"/@users/.users-moving")
	if err := os.WriteFile(top+"/@users/.users-moving/half", []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	mount()
	if a, b, c := read("anna/letter.txt"), read("anna/new.txt"), read("boris/a.txt"); a != "first" || b != "written there" || c != "a new person" || read("half") != "ERR" {
		t.Fatalf("after an older system: %q %q %q", a, b, c)
	}
	if es, _ := os.ReadDir(top + "/@var/srv/users"); len(es) != 0 {
		t.Fatalf("left in /var: %v", es)
	}
	if out := btrfslab.Must(t, "ls", "-A", m.System); out != "snapshots\nusers" {
		t.Errorf("left beside: %q", out)
	}
	if !strings.Contains(strings.Join(b.Log, "\n"), "cp -a -u") {
		t.Error("the test does not look at the copy")
	}
}

// A machine whose system disk is ext4 keeps the folders in /var.
func TestPersonalFoldersWithoutBtrfs(t *testing.T) {
	d := t.TempDir()
	m := &Manager{Run: answers{"findmnt": "ext4 /dev/sda3\n"}, System: d + "/system", Users: d + "/users", Usage: func(string) (uint64, uint64, bool) { return 1, 1, false }}
	if err := m.MountUsers(context.Background()); err != nil {
		t.Fatal(err)
	}
	if exists(m.System) || !exists(m.Users) {
		t.Error("something was made")
	}
}

// BUG-866: a start without the data disk leaves folders of people in the
// place of the copies. That does not keep the copies on the system's part.
func TestTimeMachineIsMountedOverEmptyFolders(t *testing.T) {
	for _, c := range []struct {
		name   string
		file   string
		mounts bool
	}{
		{"empty folders", "", true},
		{"copies of an older system", "anna/mac.sparsebundle/Info.plist", false},
	} {
		dir := t.TempDir()
		if err := errors.Join(os.MkdirAll(dir+"/anna/mac.sparsebundle", 0o700), os.MkdirAll(dir+"/boris", 0o700)); err != nil {
			t.Fatal(err)
		}
		if c.file != "" {
			if err := os.WriteFile(filepath.Join(dir, c.file), nil, 0o600); err != nil {
				t.Fatal(err)
			}
		}
		r := &record{}
		m := &Manager{Run: r, Disk: "/dev/data", Usage: func(string) (uint64, uint64, bool) { return 1, 1, false }}
		if err := m.MountTimeMachine(context.Background(), dir); err != nil {
			t.Fatal(err)
		}
		if got := slices.Contains(r.log, "mount -t btrfs -o noatime,compress=zstd:1,subvol=/@timemachine /dev/data "+dir); got != c.mounts {
			t.Errorf("%s: mounted %v: %q", c.name, got, r.log)
		}
	}
}

type record struct{ log []string }

func (r *record) Run(_ context.Context, _, name string, args ...string) (string, error) {
	r.log = append(r.log, strings.Join(append([]string{name}, args...), " "))
	return "", nil
}

type answers map[string]string

func (a answers) Run(_ context.Context, _, name string, _ ...string) (string, error) {
	return a[name], nil
}
