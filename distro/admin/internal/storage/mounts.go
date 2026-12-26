// SPDX-License-Identifier: MPL-2.0

//go:build unix

package storage

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// Files of the mount table, changed by tests.
var (
	settle        = 500 * time.Millisecond
	mountinfoFile = "/proc/self/mountinfo"
	utabFile      = "/run/mount/utab"
)

// KeepMounted sees to it that a pool stays mounted when one of its disks dies,
// and that nothing can be written past a pool that is not mounted (BUG-398).
//
// systemd takes a mount down with its disk unless the option notBound says
// otherwise. The kernel does not know that option: libmount keeps it in
// /run/mount/utab, under the name of the disk. btrfs shows a pool of several
// disks under the name of one of them, and under another one once that disk is
// lost or replaced. The option is not found then, and systemd ties the pool to
// the new name. So the names in utab are kept right here, under the lock of
// libmount; a remount does not do it.
//
// It runs after every mount of a pool (kinolune-pool-mounts.service), when a
// disk goes (90-kinolune-pools.rules), after a replacement, after a pool is
// made and every five minutes, always in the mount namespace of the system.
// That also repairs pools made earlier.
//
// up: a pool that systemd could not mount is mounted here (bringUp). Only after
// a mount was tried, never by the timer: an administrator may have stopped the
// pool on purpose, to check its disks.
func KeepMounted(ctx context.Context, run Runner, p Paths, up bool) error {
	var errs []error
	var targets []string
	for _, x := range List(p) {
		if up {
			mounted, err := bringUp(ctx, run, p, x)
			if mounted {
				mountFolders(ctx, run, p, x.Name)
			}
			errs = append(errs, err)
		}
		pool, media := filepath.Join(p.Pools, x.Name), filepath.Join(p.Media, x.Name)
		targets = append(targets, pool, media, filepath.Join(media, ".snapshots"))
		for _, dir := range []string{pool, media} {
			if out, err := run.Run(ctx, "", "unshare", "--mount", "sh", "-c", lockScript, "kinolune-mounts", filepath.Dir(dir), filepath.Base(dir)); err != nil {
				errs = append(errs, fmt.Errorf("the folder under %s stays writable: %w: %s", dir, err, strings.TrimSpace(out)))
			}
		}
	}
	for _, x := range List(p) {
		if x.UUID != "" {
			errs = append(errs, startCheck(ctx, run, p, x))
		}
	}
	// A mount that comes while this runs starts no second run: systemd takes
	// the running one for it. So look again until nothing is new.
	for i := range 20 {
		changed, err := keepOption(targets)
		errs = append(errs, err)
		if err != nil || !up {
			break
		}
		if !changed && i > 0 {
			break
		}
		time.Sleep(settle)
	}
	return errors.Join(errs...)
}

// outside runs commands by systemd, in the mount namespace of the system: the
// helpers of the admin have one of their own.
type outside struct{ Runner }

func (o outside) Run(ctx context.Context, stdin, name string, args ...string) (string, error) {
	return o.Runner.Run(ctx, stdin, "systemd-run", append([]string{"--wait", "--collect", "--quiet", name}, args...)...)
}

// mountAs mounts dir as its unit says, but from the disk src and without
// systemd, which would wait for the disk that has the UUID of the pool. That
// name may go to a disk that is being filled and not ready, or to one that was
// replaced earlier and is still in the machine; btrfs refuses the latter
// ("File exists").
func mountAs(ctx context.Context, run Runner, p Paths, dir, src, more string) error {
	data, err := os.ReadFile((&Creator{Paths: p}).unitPath(dir))
	if err != nil {
		return err
	}
	unit := map[string]string{}
	for _, l := range strings.Split(string(data), "\n") {
		if k, v, ok := strings.Cut(l, "="); ok {
			unit[k] = v
		}
	}
	what := unit["What"]
	if strings.HasPrefix(what, "/dev/disk/by-uuid/") {
		what = src
	}
	if out, err := run.Run(ctx, "", "mount", "-o", more+unit["Options"], what, dir); err != nil {
		return fmt.Errorf("mount %s: %w: %s", dir, err, strings.TrimSpace(out))
	}
	return nil
}

// mountFolders mounts the media folder of a mounted pool and its previous
// versions. Only together with a pool that was not mounted: restoring a
// version takes the folder down for a moment, and it must stay down then.
func mountFolders(ctx context.Context, run Runner, p Paths, pool string) {
	src := ""
	mnt := filepath.Join(p.Pools, pool)
	if data, err := os.ReadFile(mountinfoFile); err == nil {
		src = mountsAt(string(data), map[string]bool{mnt: true})[mnt].src
	}
	if src == "" {
		src = "UUID=" + poolUUID(p, pool)
	}
	media := filepath.Join(p.Media, pool)
	for _, dir := range []string{media, filepath.Join(media, ".snapshots")} {
		if _, _, mounted := Usage(dir); !mounted {
			_ = mountAs(ctx, run, p, dir, src, "") // the state tells (FolderAway)
		}
	}
}

// bringUp mounts a pool of several disks that systemd could not, from a disk
// that is up to date by its own records (judge). What is not clear stays
// unmounted, and the state says why.
func bringUp(ctx context.Context, run Runner, p Paths, x Pool) (bool, error) {
	mnt := filepath.Join(p.Pools, x.Name)
	if _, _, mounted := Usage(mnt); mounted || x.UUID == "" || !layoutRE.MatchString(x.Layout) {
		return false, nil
	}
	v := look(ctx, run, x.UUID)
	if v.Problem != "" {
		return false, nil
	}
	if v.Check {
		// Before the mount: from then on both disks look equally new.
		if err := p.markCheck(x.UUID); err != nil {
			return false, fmt.Errorf("pool %s is not mounted, its check cannot be noted: %w", x.Name, err)
		}
	}
	more := ""
	if v.Cancel {
		more = "degraded," // the only way btrfs mounts it without the new disk
	}
	if err := mountAs(ctx, run, p, mnt, v.Mount, more); err != nil {
		return false, err
	}
	if v.Cancel {
		if out, _ := run.Run(ctx, "", "btrfs", "replace", "status", "-1", mnt); strings.Contains(out, "suspended on ") {
			if out, err := run.Run(ctx, "", "btrfs", "replace", "cancel", mnt); err != nil {
				return true, fmt.Errorf("the replacement that was cut off is not cancelled: %w: %s", err, strings.TrimSpace(out))
			}
		}
	}
	return true, nil
}

// The mark of a pool that has to be checked: a disk with older data is in it.
// It lies on the disk of the system and outlives restarts; the check takes it
// away when both copies are the same (poolScript).
func (p Paths) checkMark(uuid string) string { return filepath.Join(p.Checks, uuid) }

func (p Paths) markCheck(uuid string) error {
	if err := os.MkdirAll(p.Checks, 0o755); err != nil {
		return err
	}
	return os.WriteFile(p.checkMark(uuid), []byte("wanted\n"), 0o644)
}

// startCheck compares both copies of a marked pool in a unit of its own. A
// check that a restart cut off begins again.
func startCheck(ctx context.Context, run Runner, p Paths, x Pool) error {
	mark := p.checkMark(x.UUID)
	if data, err := os.ReadFile(mark); err != nil || strings.HasPrefix(string(data), "failed") {
		return nil
	}
	mnt := filepath.Join(p.Pools, x.Name)
	if _, _, mounted := Usage(mnt); !mounted {
		return nil
	}
	unit := "kinolune-check-" + x.Name + ".service"
	if _, err := run.Run(ctx, "", "systemctl", "is-active", "--quiet", unit); err == nil {
		return nil
	}
	_, _ = run.Run(ctx, "", "systemctl", "reset-failed", unit)
	cmd := poolCommand(Pool{UUID: x.UUID}, mnt, "", "", mark)
	if out, err := run.Run(ctx, "", "systemd-run", append([]string{"--unit=" + unit, "--service-type=exec", "--expand-environment=no",
		"--description=Kinolune OS: both copies of the pool " + x.Name + " are compared"}, cmd...)...); err != nil {
		return fmt.Errorf("the check of pool %s was not started: %w: %s", x.Name, err, strings.TrimSpace(out))
	}
	return nil
}

// Checked takes the mark of a pool away after a scrub without errors.
func Checked(p Paths, x Pool) { _ = os.Remove(p.checkMark(x.UUID)) }

// lockScript makes the folder under a mount unwritable: without the pool a
// write fails instead of landing on the disk of the system. The folder is
// reached through its parent, bound without what is mounted in it.
const lockScript = `set -eu
under=$(mktemp -d /run/kinolune-under.XXXXXX)
trap 'umount "$under" 2>/dev/null || true; rmdir "$under"' EXIT
mount --bind "$1" "$under"
[ -d "$under/$2" ] || exit 0
chattr +i "$under/$2"`

// unmangle undoes the octal escapes of mountinfo.
var unmangle = strings.NewReplacer(`\040`, " ", `\011`, "\t", `\012`, "\n", `\134`, `\`)

type mount struct{ src, root string }

// mountsAt reads what is mounted at the targets want from a mountinfo.
func mountsAt(info string, want map[string]bool) map[string]mount {
	mounted := map[string]mount{}
	for _, l := range strings.Split(info, "\n") {
		left, right, ok := strings.Cut(l, " - ")
		f, g := strings.Fields(left), strings.Fields(right)
		if !ok || len(f) < 5 || len(g) < 2 || !want[unmangle.Replace(f[4])] {
			continue
		}
		mounted[f[4]] = mount{src: g[1], root: f[3]} // the last one lies on top
	}
	return mounted
}

// keepOption writes notBound into utab for every target that is mounted,
// under the disk the kernel names now.
func keepOption(targets []string) (changed bool, err error) {
	want := map[string]bool{}
	for _, t := range targets {
		want[t] = true
	}
	info, err := os.ReadFile(mountinfoFile)
	if err != nil {
		return false, err
	}
	mounted := mountsAt(string(info), want)
	if len(mounted) == 0 {
		return false, nil
	}
	lock, err := os.OpenFile(utabFile+".lock", os.O_RDONLY|os.O_CREATE|syscall.O_CLOEXEC, 0o644)
	if err != nil {
		return false, err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return false, err
	}
	old, err := os.ReadFile(utabFile)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return false, err
	}
	var out strings.Builder
	for sc := bufio.NewScanner(strings.NewReader(string(old))); sc.Scan(); {
		fields := strings.Fields(sc.Text())
		target := ""
		for _, x := range fields {
			if v, ok := strings.CutPrefix(x, "TARGET="); ok {
				target = v
			}
		}
		if m, ok := mounted[target]; ok {
			delete(mounted, target)
			opts := false
			for i, x := range fields {
				switch k, v, _ := strings.Cut(x, "="); k {
				case "SRC":
					fields[i] = "SRC=" + m.src
				case "ROOT":
					fields[i] = "ROOT=" + m.root
				case "OPTS":
					opts = true
					if !strings.Contains(","+v+",", ","+notBound+",") {
						fields[i] = "OPTS=" + strings.TrimPrefix(v+","+notBound, ",")
					}
				}
			}
			if !opts {
				fields = append(fields, "OPTS="+notBound)
			}
		}
		out.WriteString(strings.Join(fields, " ") + "\n")
	}
	for _, t := range targets {
		if m, ok := mounted[t]; ok {
			fmt.Fprintf(&out, "SRC=%s TARGET=%s ROOT=%s OPTS=%s\n", m.src, t, m.root, notBound)
		}
	}
	if out.String() == string(old) {
		return false, nil
	}
	// As libmount does: a new file in its place.
	tmp, err := os.CreateTemp(filepath.Dir(utabFile), "utab.")
	if err != nil {
		return false, err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.WriteString(out.String())
	if err = errors.Join(err, tmp.Chmod(0o644), tmp.Close()); err != nil {
		return false, err
	}
	if err := os.Rename(tmp.Name(), utabFile); err != nil {
		return false, err
	}
	// Closing this file is how libmount tells systemd to read the table anew.
	event, err := os.OpenFile(utabFile+".event", os.O_WRONLY|os.O_CREATE|syscall.O_CLOEXEC, 0o644)
	if err != nil {
		return false, err
	}
	return true, event.Close()
}
