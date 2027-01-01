// SPDX-License-Identifier: MPL-2.0

package backup

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/btrfslab"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// repo runs restic itself on the disk of v.
func (n *nas) repo(t *testing.T, v View, args ...string) string {
	t.Helper()
	mnt := t.TempDir()
	btrfslab.Must(t, "mount", n.lab.Disks[v.Disk], mnt)
	defer btrfslab.Must(t, "umount", mnt)
	cmd := exec.Command("restic", append([]string{"--no-cache", "-r", mnt + "/" + Folder + "/homenas", "--password-file", n.file("keys", v.ID)}, args...)...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("restic %v: %s", args, out)
	}
	return string(out)
}

// A year without copies, or a clock a year ahead, and then one more: the
// history stays. So it does beside copies dated in the future.
func TestHistoryOutlivesTheClock(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "500M")
	src := t.TempDir()
	add := func(days int) {
		at := time.Now().AddDate(0, 0, days).Format("2006-01-02 15:04:05")
		n.repo(t, v, "backup", "--host", "homenas", "--tag", "kinolune", "--time", at, src)
	}
	for i := range 5 {
		add(-400 - i)
	}
	n.job(t, v.ID)
	if st := n.status(v.ID); len(st.Copies) != 6 || st.Pruned.IsZero() {
		t.Fatalf("%d copies of 6", len(st.Copies))
	}
	for i := range 3 {
		add(1000 + i)
	}
	n.job(t, v.ID)
	if st := n.status(v.ID); len(st.Copies) < 9 {
		t.Fatalf("%d copies", len(st.Copies))
	}
}

// The status was written under a clock three years ahead: the next run of the
// timer starts the job, and everything is checked again.
func TestStatusFromTheFuture(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	real := n.now
	n.now = real.AddDate(3, 0, 0)
	n.job(t, v.ID)
	n.now = real
	var started []string
	n.lab.Systemctl = func(args []string) (string, error) {
		if args[0] == "start" {
			started = append(started, args...)
		}
		return "", nil
	}
	if err := n.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(started, jobUnit(v.ID)) || !slices.Contains(started, "--no-block") {
		t.Fatalf("%v", started)
	}
	if s := n.Views()[0].Status; !s.Success.IsZero() {
		t.Fatalf("the page shows a good copy of %v", s.Success)
	}
	if st := n.job(t, v.ID); st.Success.After(real) || st.Trial.After(real) || st.DataChecked.After(real) || st.Pruned.After(real) {
		t.Fatalf("%+v", st)
	}
	// Without its disk nothing can start: the owner hears of it at once.
	st := n.status(v.ID)
	st.Started, st.Success = real.AddDate(3, 0, 0), real.AddDate(3, 0, 0)
	if err := n.saveStatus(v.ID, st); err != nil {
		t.Fatal(err)
	}
	if _, err := n.edit(v.ID, func(t *Target) error { t.Created = real.AddDate(0, -1, 0); return nil }); err != nil {
		t.Fatal(err)
	}
	delete(n.lab.Disks, v.Disk)
	if err := n.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if n.notices["stale:"+v.ID].Params["last"] != "—" {
		t.Fatalf("%v", n.notices)
	}
}

// Old archives have names that are not UTF-8: they are copied and come back,
// and do not make a sound copy "damaged".
func TestNamesNotUTF8(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	photos := n.lab.Paths.Pools + "/tank/photos/"
	put(t, photos+"latin1-\xe9t\xe9.txt", 1000, 980, 100)
	put(t, photos+"d\xe9/inside.txt", 1000, 980, 100)
	put(t, photos+"it's \"odd\" * [x]\n.txt", 1000, 980, 100)
	put(t, photos+"-снег.txt", 1000, 980, 100)
	v := n.disk(t, "300M")
	if st := n.job(t, v.ID); st.Trial.IsZero() || len(n.notices) != 1 {
		t.Fatalf("%+v %v", st, n.notices)
	}
	want := tree(t, photos)
	btrfslab.Must(t, "sh", "-c", "rm -rf "+photos+"* "+photos+"-*")
	r := n.restoreNow(t, Restore{Target: v.ID, Copy: n.status(v.ID).Copies[0].ID, Source: "tank/photos", Pool: "tank", Subvolume: "photos"})
	if got := tree(t, photos); r.State != "done" || fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("%+v\n got %v\nwant %v", r, got, want)
	}
}

// What a power cut leaves goes with the next run of the timer, whether its
// target is still there or not; what a running restore works on stays.
func TestLeftovers(t *testing.T) {
	ctx := context.Background()
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	top := n.lab.Paths.Pools + "/tank"
	if err := os.MkdirAll(top+"/snapshots", 0o755); err != nil {
		t.Fatal(err)
	}
	leave := func(rid, bid string) []string {
		var out []string
		for _, p := range []string{top + "/.restore-" + rid, top + "/snapshots/.backup-" + bid + "-photos"} {
			btrfslab.Must(t, "btrfs", "-q", "subvolume", "create", p)
			put(t, p+"/files/x", 0, 0, 1<<20)
			out = append(out, p)
		}
		p := filepath.Dir(n.Users) + "/.restore-" + rid
		put(t, p+"/files/anna/x", 0, 0, 100)
		return append(out, p)
	}
	gone := func(ps []string) {
		t.Helper()
		for _, p := range ps {
			if _, err := os.Lstat(p); err == nil {
				t.Fatalf("%s stays", p)
			}
		}
	}
	r := Restore{ID: newID(), Target: v.ID, State: "running", Source: "users", Started: n.now}
	if err := n.saveRestore(r); err != nil {
		t.Fatal(err)
	}
	ps := leave(r.ID, v.ID)
	n.lab.Systemctl = func(args []string) (string, error) {
		if args[len(args)-1] == restoreUnit(r.ID) {
			return "activating\n", nil
		}
		return "", nil
	}
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(ps[0]); err != nil {
		t.Fatal("the folder of a running restore was deleted")
	}
	n.lab.Systemctl = nil
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	gone(ps)
	if n.Restores()[0].State != "failed" {
		t.Fatalf("%+v", n.Restores())
	}
	// Taking the backup off the list cleans up after it, and so does the
	// timer for one that is already off.
	ps = leave(newID(), v.ID)
	if err := n.Delete(ctx, v.ID); err != nil {
		t.Fatal(err)
	}
	gone(ps[1:2])
	ps = append(ps, leave(newID(), newID())...)
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	gone(ps)
}

// A restore that starts or ends while the timer looks around is left alone:
// its folder is not swept away, and its end is not written over.
func TestTickBesideRestores(t *testing.T) {
	ctx := context.Background()
	n := newNAS(t, oldPasswd, oldGroup)
	top := n.lab.Paths.Pools + "/tank"
	save := func(r Restore) {
		t.Helper()
		if err := n.saveRestore(r); err != nil {
			t.Fatal(err)
		}
	}
	state := func(id string) string {
		for _, r := range n.Restores() {
			if r.ID == id {
				return r.State
			}
		}
		return ""
	}
	asked := Restore{ID: newID(), State: "queued", Source: "users", Started: n.now}
	ending := Restore{ID: newID(), State: "running", Source: "users", Started: n.now.Add(-time.Hour)}
	starting := Restore{ID: newID(), State: "running", Source: "tank/photos", Started: n.now}
	save(asked)
	save(ending)
	if err := os.MkdirAll(top+"/snapshots", 0o755); err != nil {
		t.Fatal(err)
	}
	stage := top + "/.restore-" + starting.ID
	btrfslab.Must(t, "btrfs", "-q", "subvolume", "create", top+"/snapshots/.backup-"+newID()+"-photos")
	n.lab.Systemctl = func(args []string) (string, error) {
		if args[len(args)-1] == restoreUnit(ending.ID) {
			ending.State = "done"
			save(ending)
		}
		return "inactive\n", nil
	}
	run := n.Run
	n.Run = hookRunner{run, func(name string, args []string) {
		if name == "btrfs" && args[1] == "delete" && strings.Contains(args[2], ".backup-") {
			save(starting)
			btrfslab.Must(t, "btrfs", "-q", "subvolume", "create", stage)
		}
	}}
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	n.Run = run
	if _, err := os.Lstat(stage); err != nil {
		t.Fatal("the folder of a restore that has just started was deleted")
	}
	if a, e := state(asked.ID), state(ending.ID); a != "queued" || e != "done" || len(n.notices) != 0 {
		t.Fatalf("%s, %s, %v", a, e, n.notices)
	}
	// Nothing came of it in a minute.
	n.now = n.now.Add(2 * time.Minute)
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(stage); err == nil || state(asked.ID) != "failed" || state(starting.ID) != "failed" {
		t.Fatalf("%v %+v", err, n.Restores())
	}
}

type hookRunner struct {
	storage.Runner
	before func(name string, args []string)
}

func (r hookRunner) Run(ctx context.Context, in, name string, args ...string) (string, error) {
	r.before(name, args)
	return r.Runner.Run(ctx, in, name, args...)
}

// A suspect that was deleted since is missing, whatever its name says.
func TestSuspectNamedDamaged(t *testing.T) {
	m := &Manager{Restic: func(_ context.Context, _ []string, _ io.Writer, args ...string) error {
		if args[0] == "dump" {
			return &ResticError{Exit: 1, Text: "cannot dump file: path " + args[2] + ": not found in snapshot"}
		}
		return nil
	}}
	f := sourceRoot + "/tank/photos/damaged car.jpg"
	if bad, missing, err := m.trial(context.Background(), nil, "x", []string{f}); err != nil || len(bad) != 0 || len(missing) != 1 {
		t.Fatalf("%v %v %v", bad, missing, err)
	}
}

// The old key cannot be removed: the new one is given all the same, copies go
// on, and the old one goes with the next of them.
func TestRenewWithoutLuck(t *testing.T) {
	ctx := context.Background()
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	broken := true
	n.Restic = func(ctx context.Context, env []string, out io.Writer, args ...string) error {
		if broken && len(args) > 1 && args[1] == "remove" {
			return &ResticError{Exit: 1, Text: "connection reset by peer"}
		}
		return ExecRestic(ctx, env, out, args...)
	}
	first, err := n.Renew(ctx, v.ID)
	if err != nil || first == "" {
		t.Fatalf("%q %v", first, err)
	}
	if w := n.Views()[0]; w.Pending == nil || w.Pending.Tail != "" || !w.Confirmed || !w.Due(Status{}, n.now) {
		t.Fatalf("%+v", w)
	}
	// "Later": a day after, a notice; a second key makes the first one useless.
	n.now = n.now.Add(25 * time.Hour)
	if err := n.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if n.notices["key:"+v.ID].Code != notify.CodeBackupKeyWaits {
		t.Fatalf("%v", n.notices)
	}
	second, err := n.Renew(ctx, v.ID)
	if err != nil {
		t.Fatal(err)
	}
	if err := n.Confirm(ctx, v.ID, first[30:]); err == nil {
		t.Fatal("the end of a key that was replaced is accepted")
	}
	if err := n.Confirm(ctx, v.ID, second[30:]); err != nil {
		t.Fatal(err)
	}
	if tg, _ := n.Target(v.ID); len(tg.Retired) != 2 {
		t.Fatalf("%+v", tg)
	}
	if _, ok := n.notices["key:"+v.ID]; ok {
		t.Fatal("the notice stays")
	}
	broken = false
	n.job(t, v.ID)
	if tg, _ := n.Target(v.ID); len(tg.Retired) != 0 || n.keyCount(t, v.ID) != 2 {
		t.Fatalf("%+v", tg)
	}
}

// A target nobody confirmed for a day is not silent.
func TestNeverConfirmed(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	s := usb()
	s.Disk, s.Folder = n.lab.AddDisk("300M", "ext4"), ""
	v, _, err := n.Create(context.Background(), s, Secret{})
	if err != nil {
		t.Fatal(err)
	}
	n.now = n.now.Add(25 * time.Hour)
	if err := n.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if n.notices["key:"+v.ID].Level != notify.Warning {
		t.Fatalf("%v", n.notices)
	}
}

// "The disk can be unplugged" is not on the page while it is in use.
func TestDiskNotice(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	n.job(t, v.ID)
	seen := 0
	n.Restic = func(ctx context.Context, env []string, out io.Writer, args ...string) error {
		if _, ok := n.notices["disk:"+v.ID]; ok {
			t.Errorf("the notice is up during restic %s", args[0])
		}
		seen++
		return ExecRestic(ctx, env, out, args...)
	}
	n.job(t, v.ID)
	if _, ok := n.notices["disk:"+v.ID]; !ok || seen < 4 {
		t.Fatalf("%d runs, %v", seen, n.notices)
	}
	if _, err := n.Inspect(context.Background(), v.ID, n.status(v.ID).Copies[0].ID); err != nil {
		t.Fatal(err)
	}
}

// A file that came back different is tried again until it is right.
func TestMismatchIsRemembered(t *testing.T) {
	ctx := context.Background()
	n := newNAS(t, oldPasswd, oldGroup)
	photos := n.lab.Paths.Pools + "/tank/photos/"
	for i := range 400 {
		put(t, fmt.Sprintf("%s%03d.jpg", photos, i), 1000, 980, 1000)
	}
	v := n.disk(t, "300M")
	n.job(t, v.ID)
	bad := true
	n.Restic = func(ctx context.Context, env []string, out io.Writer, args ...string) error {
		if bad && args[0] == "dump" && strings.HasSuffix(args[2], "/123.jpg") {
			_, _ = io.WriteString(out, "something else")
			return nil
		}
		return ExecRestic(ctx, env, out, args...)
	}
	// The trial of the month found it.
	st := n.status(v.ID)
	st.Suspect, st.Unread, st.CheckError = []string{sourceRoot + "/tank/photos/123.jpg"}, 8, "different"
	if err := n.saveStatus(v.ID, st); err != nil {
		t.Fatal(err)
	}
	n.raise("check:"+v.ID, notify.CodeBackupCheckFailed, notify.Critical, nil)
	for i := range 4 {
		n.now = n.now.Add(3 * time.Hour)
		if err := n.Job(ctx, v.ID); ErrorCode(err) != FailMismatch {
			t.Fatalf("run %d: %v", i, err)
		}
		if _, ok := n.notices["check:"+v.ID]; !ok || n.status(v.ID).CheckError == "" {
			t.Fatalf("run %d: forgotten", i)
		}
	}
	// The file is deleted, so it cannot be tried any more: all the data has
	// to be read once (an eighth a week) before the notice goes.
	if err := os.Remove(photos + "123.jpg"); err != nil {
		t.Fatal(err)
	}
	bad = false
	weeks := 0
	for ; weeks < 12; weeks++ {
		n.now = n.now.AddDate(0, 0, 8)
		if st := n.job(t, v.ID); st.CheckError == "" {
			break
		}
		if _, ok := n.notices["check:"+v.ID]; !ok {
			t.Fatal("the notice went before the page")
		}
	}
	if _, ok := n.notices["check:"+v.ID]; ok || weeks != 7 {
		t.Fatalf("after %d weeks: %v", weeks+1, n.notices)
	}
	// Right again: one good run is enough.
	put(t, photos+"123.jpg", 1000, 980, 1000)
	st = n.status(v.ID)
	st.Suspect, st.Unread, st.CheckError = []string{sourceRoot + "/tank/photos/123.jpg"}, 8, "different"
	if err := n.saveStatus(v.ID, st); err != nil {
		t.Fatal(err)
	}
	if st := n.job(t, v.ID); st.CheckError != "" || len(st.Suspect) != 0 {
		t.Fatalf("%+v", st)
	}
}

// The disk stops answering at each stage: it is called a disk, soon.
func TestDiskGoesAway(t *testing.T) {
	if err := exec.Command("dmsetup", "version").Run(); err != nil {
		t.Skip("no device mapper")
	}
	for _, stage := range []string{"backup", "forget", "check", "dump"} {
		t.Run(stage, func(t *testing.T) {
			n := newNAS(t, oldPasswd, oldGroup)
			fill(t, n)
			uuid := n.lab.AddDisk("400M", "ext4")
			name, dev := "kl-dist027-"+newID(), n.lab.Disks[uuid]
			size := btrfslab.Must(t, "blockdev", "--getsz", dev)
			btrfslab.Must(t, "dmsetup", "create", "--noudevsync", name, "--table", "0 "+size+" linear "+dev+" 0")
			btrfslab.Must(t, "dmsetup", "mknodes", name)
			t.Cleanup(func() { _ = exec.Command("dmsetup", "remove", "--noudevsync", "--retry", name).Run() })
			n.lab.Disks[uuid] = "/dev/mapper/" + name
			n.Watch = time.Second
			s := usb()
			s.Disk, s.Folder = uuid, ""
			v, key, err := n.Create(context.Background(), s, Secret{})
			if err != nil {
				t.Fatal(err)
			}
			if err := n.Confirm(context.Background(), v.ID, key[30:]); err != nil {
				t.Fatal(err)
			}
			n.Restic = func(ctx context.Context, env []string, out io.Writer, args ...string) error {
				if args[0] == stage {
					btrfslab.Must(t, "dmsetup", "suspend", "--noflush", "--nolockfs", "--noudevsync", name)
					btrfslab.Must(t, "dmsetup", "load", name, "--table", "0 "+size+" error")
					btrfslab.Must(t, "dmsetup", "resume", "--noudevsync", name)
				}
				return ExecRestic(ctx, env, out, args...)
			}
			start := time.Now()
			err = n.Job(context.Background(), v.ID)
			took := time.Since(start)
			t.Logf("%v: %v", took, err)
			if st := n.status(v.ID); ErrorCode(err) != FailDisk || st.CheckError != "" || n.notices["backup:"+v.ID].Params["reason"] != FailDisk {
				t.Fatalf("%s: %v %+v", ErrorCode(err), err, n.notices)
			}
			if took > 90*time.Second {
				t.Fatalf("took %v", took)
			}
		})
	}
}

// While a long copy to one place runs, a file comes back from another, the
// timer is not held up, and the owner can stop the copy.
func TestLongJob(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	slow, other := n.disk(t, "300M"), n.disk(t, "300M")
	n.job(t, other.ID)
	var running atomic.Bool
	n.Restic = func(ctx context.Context, env []string, out io.Writer, args ...string) error {
		if args[0] == "backup" && strings.Contains(strings.Join(env, " "), "disk"+slow.ID) {
			running.Store(true)
			<-ctx.Done()
			return ctx.Err()
		}
		return ExecRestic(ctx, env, out, args...)
	}
	ctx, stop := context.WithCancel(context.Background())
	done, turn := make(chan error, 1), make(chan error, 1)
	go func() { done <- n.Job(ctx, slow.ID) }()
	for !running.Load() {
		time.Sleep(50 * time.Millisecond)
	}
	// Its own place is busy, the other one is not.
	if _, err := n.Inspect(ctx, slow.ID, strings.Repeat("0", 64)); err == nil {
		t.Fatal("no such copy")
	}
	if err := n.Delete(ctx, slow.ID); !errors.Is(err, ErrBusy) {
		t.Fatalf("%v", err)
	}
	r := n.restoreNow(t, Restore{Target: other.ID, Copy: n.status(other.ID).Copies[0].ID, Source: "tank/photos", Pool: "tank", Subvolume: "photos"})
	if r.State != "done" {
		t.Fatalf("%+v", r)
	}
	// The other job waits for its turn; the timer goes on and tells what is
	// overdue.
	waits, leave := context.WithCancel(context.Background())
	go func() { turn <- n.Job(waits, other.ID) }()
	n.lab.Systemctl = func(args []string) (string, error) {
		if args[0] == "show" {
			return "activating\n", nil
		}
		return "", nil
	}
	n.now = n.now.AddDate(0, 0, 15)
	start := time.Now()
	if err := n.Tick(ctx); err != nil || time.Since(start) > 10*time.Second {
		t.Fatalf("%v after %v", err, time.Since(start))
	}
	if _, ok := n.notices["stale:"+other.ID]; !ok {
		t.Fatalf("%v", n.notices)
	}
	leave()
	if err := <-turn; !errors.Is(err, context.Canceled) {
		t.Fatalf("a job that waits does not stop: %v", err)
	}
	// The owner stops it: systemd sends the signal.
	n.lab.Systemctl = func(args []string) (string, error) {
		if args[0] == "stop" && args[len(args)-1] == jobUnit(slow.ID) {
			stop()
		}
		return "", nil
	}
	if err := n.Stop(context.Background(), slow.ID); err != nil {
		t.Fatal(err)
	}
	if err := <-done; ErrorCode(err) != FailCanceled {
		t.Fatalf("%v", err)
	}
	if st := n.status(slow.ID); st.Running || st.Error != FailCanceled || n.notices["backup:"+slow.ID].Code != "" {
		t.Fatalf("%+v %v", st, n.notices)
	}
	if left, _ := filepath.Glob(n.lab.Paths.Pools + "/tank/snapshots/.backup-*"); len(left) != 0 {
		t.Fatalf("left behind: %v", left)
	}
}

// The clock is not believed: nothing starts until the owner asks for a copy.
func TestClockHoldsTheTimer(t *testing.T) {
	n := newNAS(t, oldPasswd, oldGroup)
	fill(t, n)
	v := n.disk(t, "300M")
	n.Snapshots.Synced = func() bool { return false }
	starts := 0
	n.lab.Systemctl = func(args []string) (string, error) {
		if args[0] == "start" {
			starts++
		}
		return "", nil
	}
	tick := func() {
		t.Helper()
		if err := n.Tick(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	tick()
	n.now = n.now.AddDate(3, 0, 0)
	tick()
	if n.notices["clock"].Code != notify.CodeClockWrong || starts != 1 {
		t.Fatalf("%d starts, %v", starts, n.notices)
	}
	if err := n.Start(context.Background(), v.ID); err != nil {
		t.Fatal(err)
	}
	tick()
	if _, ok := n.notices["clock"]; ok || starts != 3 {
		t.Fatalf("%d starts, %v", starts, n.notices)
	}
}
