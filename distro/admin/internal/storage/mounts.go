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
)

// Files of the mount table, changed by tests.
var (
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
func KeepMounted(ctx context.Context, run Runner, p Paths) error {
	var errs []error
	var targets []string
	for _, x := range List(p) {
		pool, media := filepath.Join(p.Pools, x.Name), filepath.Join(p.Media, x.Name)
		targets = append(targets, pool, media, filepath.Join(media, ".snapshots"))
		for _, dir := range []string{pool, media} {
			if out, err := run.Run(ctx, "", "unshare", "--mount", "sh", "-c", lockScript, "kinolune-mounts", filepath.Dir(dir), filepath.Base(dir)); err != nil {
				errs = append(errs, fmt.Errorf("the folder under %s stays writable: %w: %s", dir, err, strings.TrimSpace(out)))
			}
		}
	}
	return errors.Join(append(errs, keepOption(targets))...)
}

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

// keepOption writes notBound into utab for every target that is mounted,
// under the disk the kernel names now.
func keepOption(targets []string) error {
	want := map[string]bool{}
	for _, t := range targets {
		want[t] = true
	}
	info, err := os.ReadFile(mountinfoFile)
	if err != nil {
		return err
	}
	type mount struct{ src, root string }
	mounted := map[string]mount{}
	for _, l := range strings.Split(string(info), "\n") {
		left, right, ok := strings.Cut(l, " - ")
		f, g := strings.Fields(left), strings.Fields(right)
		if !ok || len(f) < 5 || len(g) < 2 || !want[unmangle.Replace(f[4])] {
			continue
		}
		mounted[f[4]] = mount{src: g[1], root: f[3]} // the last one lies on top
	}
	if len(mounted) == 0 {
		return nil
	}
	lock, err := os.OpenFile(utabFile+".lock", os.O_RDONLY|os.O_CREATE|syscall.O_CLOEXEC, 0o644)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	old, err := os.ReadFile(utabFile)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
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
		return nil
	}
	// As libmount does: a new file in its place.
	tmp, err := os.CreateTemp(filepath.Dir(utabFile), "utab.")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.WriteString(out.String())
	if err = errors.Join(err, tmp.Chmod(0o644), tmp.Close()); err != nil {
		return err
	}
	if err := os.Rename(tmp.Name(), utabFile); err != nil {
		return err
	}
	// Closing this file is how libmount tells systemd to read the table anew.
	event, err := os.OpenFile(utabFile+".event", os.O_WRONLY|os.O_CREATE|syscall.O_CLOEXEC, 0o644)
	if err != nil {
		return err
	}
	return event.Close()
}
