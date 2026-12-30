// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/btrfslab"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
)

// These run the real restic against a real btrfs pool, a second disk and an
// S3 server (tests/backup-container.sh).

type nas struct {
	*Manager
	lab     *btrfslab.Lab
	now     time.Time
	notices map[string]notify.Notice
}

func newNAS(t *testing.T, passwd, group string) *nas {
	t.Helper()
	l := btrfslab.New(t, "2G")
	if _, err := exec.LookPath("restic"); err != nil {
		t.Skip("no restic")
	}
	n := &nas{lab: l, now: time.Now(), notices: map[string]notify.Notice{}}
	no := snapshots.Notices{Raise: func(x notify.Notice) { n.notices[x.Key] = x }, Resolve: func(k string) { delete(n.notices, k) }}
	s := &snapshots.Manager{Run: l, Paths: l.Paths, Dir: l.Dir + "/state", Notices: no, Now: func() time.Time { return n.now }, Synced: func() bool { return true }}
	n.Manager = New(l, s, no, nil)
	n.Dir, n.Cache, n.RuntimeUnits, n.Users = l.Dir+"/state", l.Dir+"/cache", l.Paths.Units, l.Dir+"/users"
	n.Passwd, n.Group = []string{l.Dir + "/passwd"}, []string{l.Dir + "/group"}
	n.Askpass, _ = filepath.Abs("../../../rootfs/usr/libexec/alpha/alpha-ssh-askpass")
	n.Hostname = func() (string, error) { return "homenas.local", nil }
	n.Present = func(uuid string) bool { _, ok := l.Disks[uuid]; return ok }
	n.Now = func() time.Time { return n.now }
	for f, text := range map[string]string{n.Passwd[0]: passwd, n.Group[0]: group} {
		if err := os.WriteFile(f, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.MkdirAll(n.Users, 0o755); err != nil {
		t.Fatal(err)
	}
	return n
}

func put(t *testing.T, path string, uid, gid, size int) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	b := make([]byte, size)
	for i := range b {
		b[i] = byte(rand.IntN(256))
	}
	if err := os.WriteFile(path, b, 0o640); err != nil {
		t.Fatal(err)
	}
	if err := os.Chown(path, uid, gid); err != nil {
		t.Fatal(err)
	}
}

// tree: path → content hash, owner, mode.
func tree(t *testing.T, dir string) map[string]string {
	t.Helper()
	out := map[string]string{}
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Name() == ".snapshots" {
			return filepath.SkipDir
		}
		fi, _ := d.Info()
		if !fi.Mode().IsRegular() {
			return nil
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		h := sha256.Sum256(b)
		st := fi.Sys().(*syscall.Stat_t)
		rel, _ := filepath.Rel(dir, p)
		out[rel] = fmt.Sprintf("%s %d:%d %v %d", hex.EncodeToString(h[:8]), st.Uid, st.Gid, fi.Mode(), fi.ModTime().UnixNano())
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

const (
	oldPasswd = "root:x:0:0:root:/root:/bin/sh\nanna:x:1000:1000:Anna K:/home/anna:/bin/bash\nboris:x:1001:1001::/home/boris:/bin/bash\n"
	oldGroup  = "root:x:0:\nalpha-users:x:980:anna,boris\nanna:x:1000:\nboris:x:1001:\n"
	// The new machine: the same people under other numbers.
	newPasswd = "root:x:0:0:root:/root:/bin/sh\nboris:x:1000:1000::/home/boris:/bin/bash\nanna:x:1001:1001:Anna K:/home/anna:/bin/bash\n"
	newGroup  = "root:x:0:\nalpha-users:x:975:anna,boris\nboris:x:1000:\nanna:x:1001:\n"
)

func fill(t *testing.T, n *nas) {
	for i := range 40 {
		put(t, fmt.Sprintf("%s/pools/tank/photos/2026/%02d.jpg", n.lab.Dir, i), 1000, 980, 200<<10)
	}
	put(t, n.lab.Media+"/film.mkv", 1001, 980, 20<<20)
	put(t, n.Users+"/anna/letter.odt", 1000, 1000, 30<<10)
	put(t, n.Users+"/boris/plan.txt", 1001, 1001, 10)
	for _, u := range []string{"anna", "boris"} {
		if err := os.Chmod(n.Users+"/"+u, 0o700); err != nil {
			t.Fatal(err)
		}
	}
}

func (n *nas) job(t *testing.T, id string) Status {
	t.Helper()
	if err := n.Job(context.Background(), id); err != nil {
		t.Fatal(err)
	}
	return n.status(id)
}

func (n *nas) restoreNow(t *testing.T, r Restore) Restore {
	t.Helper()
	ctx := context.Background()
	r, err := n.StartRestore(ctx, r)
	if err != nil {
		t.Fatal(err)
	}
	if err := n.RestoreJob(ctx, r.ID); err != nil {
		t.Fatal(err)
	}
	for _, x := range n.Restores() {
		if x.ID == r.ID {
			return x
		}
	}
	t.Fatal("the restore is not listed")
	return r
}

// A copy to a place, the machine lost, everything back on another one.
func lifeOf(t *testing.T, spec func(n *nas) (Spec, Secret)) {
	ctx := context.Background()
	old := newNAS(t, oldPasswd, oldGroup)
	fill(t, old)
	sp, sec := spec(old)
	sp.Sources = []string{"users", "tank/photos", "tank/media"}
	v, key, err := old.Create(ctx, sp, sec)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("%s: warnings %v", sp.Kind, v.Warnings)
	if v.Tail != "" {
		t.Fatal("the page got a part of the key")
	}
	// Nothing on this NAS holds the recovery key.
	if out, err := exec.Command("grep", "-rlF", key, old.lab.Dir+"/state", old.RunDir, old.Cache).CombinedOutput(); err == nil {
		t.Fatalf("the recovery key is in %s", out)
	}
	if err := old.Job(ctx, v.ID); err == nil {
		t.Fatal("ran before the key was confirmed")
	}
	if err := old.Confirm(ctx, v.ID, "AAAA"); err == nil {
		t.Fatal("a wrong group was accepted")
	}
	if err := old.Confirm(ctx, v.ID, " "+strings.ToLower(key[30:])); err != nil {
		t.Fatal(err)
	}
	if _, _, err := old.Create(ctx, sp, sec); !errors.Is(err, ErrExists) {
		t.Fatalf("a second repository in the same place: %v", err)
	}
	st := old.job(t, v.ID)
	if len(st.Copies) != 1 || st.Checked.IsZero() || st.DataChecked.IsZero() || st.Trial.IsZero() || st.Running {
		t.Fatalf("%+v", st)
	}
	want := map[string]map[string]string{
		"photos": tree(t, old.lab.Paths.Pools+"/tank/photos"), "media": tree(t, old.lab.Media), "users": tree(t, old.Users),
	}
	// The second one sends almost nothing.
	old.now = old.now.AddDate(0, 0, 1)
	put(t, old.lab.Paths.Pools+"/tank/photos/late.jpg", 1000, 980, 1000)
	want["photos"] = tree(t, old.lab.Paths.Pools+"/tank/photos")
	if st = old.job(t, v.ID); len(st.Copies) != 2 || st.Added > 200<<10 {
		t.Fatalf("added %d, copies %d", st.Added, len(st.Copies))
	}
	if left, _ := filepath.Glob(old.lab.Paths.Pools + "/tank/snapshots/.backup-*"); len(left) != 0 {
		t.Fatalf("left behind: %v", left)
	}

	// Another machine, an empty pool, only the place and the key.
	fresh := newNAS(t, newPasswd, newGroup)
	fresh.lab.Disks = old.lab.Disks
	delete(fresh.lab.Disks, "")
	if sp.Kind == KindUSB {
		fs, err := fresh.Scan(ctx, sp.Disk)
		if err != nil || len(fs) != 1 || fs[0] != "homenas" {
			t.Fatalf("scan: %v %v", fs, err)
		}
		sp.Folder = fs[0]
	}
	if _, err := fresh.Connect(ctx, sp, sec, newRecoveryKey()); ErrorCode(err) != FailKey {
		t.Fatalf("a wrong key: %v", err)
	}
	w, err := fresh.Connect(ctx, sp, sec, strings.ToLower(key))
	if err != nil {
		t.Fatal(err)
	}
	if len(w.Status.Copies) != 2 || w.Enabled {
		t.Fatalf("%+v", w)
	}
	last := w.Status.Copies[0]
	if len(last.Sources) != 3 || last.Files < 43 {
		t.Fatalf("%+v", last)
	}
	for _, u := range []string{"anna", "boris"} {
		if err := os.Mkdir(fresh.Users+"/"+u, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	remap := func(m map[string]string) map[string]string {
		out := map[string]string{}
		for k, v := range m {
			out[k] = strings.NewReplacer(" 1000:980 ", " 1001:975 ", " 1001:980 ", " 1000:975 ", " 1000:1000 ", " 1001:1001 ", " 1001:1001 ", " 1000:1000 ").Replace(v)
		}
		return out
	}
	for src, dir := range map[string]string{"tank/photos": fresh.lab.Paths.Pools + "/tank/photos", "tank/media": fresh.lab.Media, "users": fresh.Users} {
		r := fresh.restoreNow(t, Restore{Target: w.ID, Copy: last.ID, Source: src, Pool: "tank", Subvolume: filepath.Base(src)})
		if r.State != "done" || r.Files == 0 {
			t.Fatalf("%+v", r)
		}
		got, exp := tree(t, dir), remap(want[filepath.Base(src)])
		if fmt.Sprint(got) != fmt.Sprint(exp) {
			t.Fatalf("%s:\n got %v\nwant %v", src, got, exp)
		}
	}
	// Once more: what is there stays, the copy goes beside it.
	r := fresh.restoreNow(t, Restore{Target: w.ID, Copy: last.ID, Source: "tank/photos", Pool: "tank", Subvolume: "photos"})
	if !strings.Contains(r.Where, "/photos/restored-") {
		t.Fatalf("%+v", r)
	}
	if left, _ := filepath.Glob(fresh.lab.Paths.Pools + "/tank/.restore-*"); len(left) != 0 {
		t.Fatalf("left behind: %v", left)
	}
	// A new recovery key: the old one is dead.
	k2, err := fresh.Renew(ctx, w.ID)
	if err != nil {
		t.Fatal(err)
	}
	// Until the owner has it, the old one works and copies go on.
	put(t, fresh.lab.Paths.Pools+"/tank/photos/later.jpg", 1000, 975, 1000)
	if err := fresh.Change(w.ID, []string{"tank/photos"}, Daily, "03:00", true); err != nil {
		t.Fatal(err)
	}
	fresh.job(t, w.ID)
	if ks := fresh.keyCount(t, w.ID); ks != 4 { // two machines, two recovery keys
		t.Fatalf("%d keys", ks)
	}
	if err := fresh.Confirm(ctx, w.ID, k2[30:]); err != nil {
		t.Fatal(err)
	}
	if tg, _ := fresh.Target(w.ID); len(tg.Retired) != 0 || tg.Pending != nil || !tg.Confirmed {
		t.Fatalf("%+v", tg)
	}
	fresh.forgetTarget(w.ID)
	if _, err := fresh.Connect(ctx, sp, sec, key); ErrorCode(err) != FailKey {
		t.Fatalf("the old key: %v", err)
	}
	if _, err := fresh.Connect(ctx, sp, sec, k2); err != nil {
		t.Fatal(err)
	}
}

func (n *nas) keyCount(t *testing.T, id string) int {
	t.Helper()
	tg, err := n.Target(id)
	if err != nil {
		t.Fatal(err)
	}
	var ks []resticKey
	if err := n.open(context.Background(), tg, func(ctx context.Context, env []string) (err error) { ks, err = n.keys(ctx, env); return err }); err != nil {
		t.Fatal(err)
	}
	return len(ks)
}

func TestDiskLife(t *testing.T) {
	lifeOf(t, func(n *nas) (Spec, Secret) {
		s := usb()
		s.Disk, s.Folder = n.lab.AddDisk("1G", "ext4"), ""
		return s, Secret{}
	})
}

// ALPHA_S3_TEST="endpoint bucket access secret" is an S3 server to use.
func TestS3Life(t *testing.T) {
	f := strings.Fields(os.Getenv("ALPHA_S3_TEST"))
	if len(f) != 4 {
		t.Skip("ALPHA_S3_TEST is not set")
	}
	lifeOf(t, func(*nas) (Spec, Secret) {
		s := s3()
		s.Endpoint, s.Bucket, s.Prefix = f[0], f[1], "test-"+newID()
		return s, Secret{AccessKey: f[2], SecretKey: f[3]}
	})
}

func (n *nas) disk(t *testing.T, size string) View {
	t.Helper()
	s := usb()
	s.Disk, s.Folder = n.lab.AddDisk(size, "ext4"), ""
	v, key, err := n.Create(context.Background(), s, Secret{})
	if err != nil {
		t.Fatal(err)
	}
	if err := n.Confirm(context.Background(), v.ID, key[30:]); err != nil {
		t.Fatal(err)
	}
	return v
}

func TestFailures(t *testing.T) {
	ctx := context.Background()
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	n.job(t, v.ID)
	if n.notices["disk:"+v.ID].Code != notify.CodeBackupDiskDone {
		t.Fatalf("%v", n.notices)
	}
	copies := n.status(v.ID).Copies

	// Full: the old copy stays, the owner hears of it.
	put(t, n.lab.Paths.Pools+"/tank/photos/big.bin", 0, 0, 400<<20)
	if err := n.Job(ctx, v.ID); ErrorCode(err) != FailFull {
		t.Fatalf("%v", err)
	}
	x := n.notices["backup:"+v.ID]
	if x.Code != notify.CodeBackupFailed || x.Level != notify.Critical || x.Params["reason"] != FailFull {
		t.Fatalf("%+v", x)
	}
	if st := n.status(v.ID); st.Error != FailFull || st.Running || len(st.Copies) != len(copies) {
		t.Fatalf("%+v", st)
	}
	// Room again: the next one works and the notice goes.
	if err := os.Remove(n.lab.Paths.Pools + "/tank/photos/big.bin"); err != nil {
		t.Fatal(err)
	}
	n.job(t, v.ID)
	if _, ok := n.notices["backup:"+v.ID]; ok {
		t.Fatal("the notice stays after a good copy")
	}

	// A byte of the data changed: found when the data is read back.
	uuid := v.Disk
	dev := n.lab.Disks[uuid]
	mnt := t.TempDir()
	btrfslab.Must(t, "mount", dev, mnt)
	out := btrfslab.Must(t, "sh", "-c", "find '"+mnt+"/Kinolune Backup/homenas/data' -type f -size +20k")
	for _, f := range strings.Split(out, "\n") {
		btrfslab.Must(t, "chmod", "u+w", f)
		btrfslab.Must(t, "sh", "-c", "printf XXXX | dd of='"+f+"' bs=1 seek=1000 conv=notrunc 2>&1")
	}
	btrfslab.Must(t, "umount", mnt)
	// An eighth of the data each week: within eight weeks.
	var err error
	for week := 0; err == nil && week < 8; week++ {
		n.now = n.now.AddDate(0, 0, 8)
		err = n.Job(ctx, v.ID)
	}
	if ErrorCode(err) != FailDamaged {
		t.Fatalf("%v", err)
	}
	if n.notices["check:"+v.ID].Code != notify.CodeBackupCheckFailed || n.status(v.ID).CheckError == "" {
		t.Fatalf("%v", n.notices)
	}

	// The disk is not there.
	delete(n.lab.Disks, uuid)
	if err := n.Job(ctx, v.ID); ErrorCode(err) != FailDisk {
		t.Fatalf("%v", err)
	}
	// Two weeks without a good copy.
	n.now = n.now.AddDate(0, 0, 30)
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if n.notices["stale:"+v.ID].Code != notify.CodeBackupStale {
		t.Fatalf("%v", n.notices)
	}
}

// A job that was cut off by a power loss is not "running" for ever.
func TestCutOff(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	st := n.status(v.ID)
	st.Running, st.Started = true, n.now
	if err := n.saveStatus(v.ID, st); err != nil {
		t.Fatal(err)
	}
	if err := n.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if st := n.status(v.ID); st.Running || st.Error != FailStopped || n.notices["backup:"+v.ID].Code != notify.CodeBackupFailed {
		t.Fatalf("%+v %v", st, n.notices)
	}
	// Stopped by the system in the middle: the state says so, nothing stays mounted.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := n.Job(ctx, v.ID); err == nil {
		t.Fatal("no error")
	}
	if st := n.status(v.ID); st.Running || st.Error == "" {
		t.Fatalf("%+v", st)
	}
	if b, _ := os.ReadFile("/proc/mounts"); strings.Contains(string(b), "/run/alphabackup") {
		t.Fatalf("mounted: %s", b)
	}
	n.job(t, v.ID)
}

// Links in place of our folders on a strange disk lead nowhere.
func TestHostileDisk(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	s := usb()
	s.Disk, s.Folder = n.lab.AddDisk("300M", "ext4"), ""
	mnt, out := t.TempDir(), t.TempDir()
	btrfslab.Must(t, "mount", n.lab.Disks[s.Disk], mnt)
	if err := os.Symlink(out, mnt+"/"+Folder); err != nil {
		t.Fatal(err)
	}
	btrfslab.Must(t, "umount", mnt)
	if _, _, err := n.Create(context.Background(), s, Secret{}); ErrorCode(err) != FailDisk {
		t.Fatalf("%v", err)
	}
	if es, _ := os.ReadDir(out); len(es) != 0 || len(n.Targets()) != 0 {
		t.Fatalf("%v", es)
	}
}

// A pool that lacks a disk is open for reading only (BUG-421): it is copied all
// the same, and what a job that was cut off left there waits.
func TestPoolForReadingOnly(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	n.job(t, v.ID)
	top := n.lab.Paths.Pools + "/tank"
	left := top + "/snapshots/.backup-" + v.ID + "-photos"
	btrfslab.Must(t, "btrfs", "-q", "subvolume", "create", left)
	btrfslab.Must(t, "mount", "-o", "remount,ro", top)
	n.now = n.now.AddDate(0, 0, 1)
	if st := n.job(t, v.ID); st.Error != "" {
		t.Fatalf("%+v", st)
	}
	if err := n.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	btrfslab.Must(t, "mount", "-o", "remount,rw", top)
	n.job(t, v.ID)
	if _, err := os.Lstat(left); err == nil {
		t.Fatal("what was left stays")
	}
}
