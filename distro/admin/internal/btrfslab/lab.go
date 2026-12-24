// SPDX-License-Identifier: MPL-2.0

// Package btrfslab gives tests a pool on a real btrfs in a file (DIST-027).
// It needs root, loop devices and btrfs-progs: ALPHA_BTRFS_TEST=1, as
// tests/backup-container.sh sets; without it the tests are skipped.
package btrfslab

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Lab is a pool "tank" with its subvolumes mounted as on Kinolune OS.
type Lab struct {
	Paths storage.Paths
	// Dir for whatever else the test needs; Media is the pool in the share.
	Dir, Media string
	// Disks: loop devices by filesystem UUID (AddDisk).
	Disks map[string]string
	// Log of the commands.
	Log []string
	// Systemctl is called for what is not a mount unit (nil: nothing).
	Systemctl func(args []string) (string, error)
	t         *testing.T
}

// Must runs a command of the test.
func Must(t *testing.T, argv ...string) string {
	t.Helper()
	out, err := exec.Command(argv[0], argv[1:]...).CombinedOutput()
	if err != nil {
		t.Fatalf("%v: %v: %s", argv, err, out)
	}
	return strings.TrimSpace(string(out))
}

// New pool of size ("1G").
func New(t *testing.T, size string) *Lab {
	t.Helper()
	if os.Getenv("ALPHA_BTRFS_TEST") == "" {
		t.Skip("ALPHA_BTRFS_TEST is not set")
	}
	d := t.TempDir()
	l := &Lab{Dir: d, Media: d + "/media/tank", Disks: map[string]string{}, t: t,
		Paths: storage.Paths{Units: d + "/units", Pools: d + "/pools", Media: d + "/media", Work: d + "/work"}}
	top := l.Paths.Pools + "/tank"
	for _, x := range []string{l.Paths.Units, top, l.Media} {
		if err := os.MkdirAll(x, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	loop := l.loop(size)
	Must(t, "mkfs.btrfs", "-q", "-f", loop)
	t.Cleanup(func() {
		_ = exec.Command("umount", "-R", l.Media).Run()
		_ = exec.Command("umount", "-R", top).Run()
	})
	Must(t, "mount", "-o", "subvolid=5,noatime", loop, top)
	for _, sv := range storage.Subvolumes {
		Must(t, "btrfs", "-q", "subvolume", "create", top+"/"+sv)
	}
	Must(t, "mount", "-o", "subvol=media,noatime", loop, l.Media)
	for path, opts := range map[string]string{top: "subvolid=5,noatime", l.Media: "subvol=media,noatime"} {
		u := fmt.Sprintf("[Mount]\nWhat=%s\nWhere=%s\nOptions=%s\n", loop, path, opts)
		unit := strings.ReplaceAll(strings.Trim(path, "/"), "/", "-") + ".mount"
		if err := os.WriteFile(filepath.Join(l.Paths.Units, unit), []byte(u), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return l
}

func (l *Lab) loop(size string) string {
	f, err := os.CreateTemp(l.Dir, "disk-*.img")
	if err != nil {
		l.t.Fatal(err)
	}
	f.Close()
	Must(l.t, "truncate", "-s", size, f.Name())
	dev := Must(l.t, "losetup", "-f", "--show", f.Name())
	l.t.Cleanup(func() { _ = exec.Command("losetup", "-d", dev).Run() })
	return dev
}

// AddDisk makes one more disk with a filesystem and returns its UUID.
func (l *Lab) AddDisk(size, fs string) string {
	l.t.Helper()
	dev := l.loop(size)
	Must(l.t, "mkfs."+fs, dev)
	uuid := Must(l.t, "blkid", "-p", "-s", "UUID", "-o", "value", dev)
	l.Disks[uuid] = dev
	return uuid
}

// Run implements storage.Runner: real commands, systemctl acted out.
func (l *Lab) Run(ctx context.Context, _ string, name string, args ...string) (string, error) {
	l.Log = append(l.Log, name+" "+strings.Join(args, " "))
	switch name {
	case "systemctl":
		return l.systemctl(args)
	case "lsblk":
		var ds []string
		for uuid, dev := range l.Disks {
			fs := Must(l.t, "blkid", "-p", "-s", "TYPE", "-o", "value", dev)
			ds = append(ds, fmt.Sprintf(`{"name":%q,"uuid":%q,"fstype":%q,"ro":false,"mountpoints":[null]}`, dev, uuid, fs))
		}
		return `{"blockdevices":[` + strings.Join(ds, ",") + `]}`, nil
	}
	out, err := exec.CommandContext(ctx, name, args...).CombinedOutput()
	if err != nil {
		return string(out), fmt.Errorf("%s %v: %v: %s", name, args, err, out)
	}
	return string(out), nil
}

func (l *Lab) systemctl(args []string) (string, error) {
	unit := args[len(args)-1]
	if !strings.HasSuffix(unit, ".mount") {
		if l.Systemctl != nil {
			return l.Systemctl(args)
		}
		return "", nil
	}
	b, err := os.ReadFile(filepath.Join(l.Paths.Units, unit))
	if err != nil {
		return "", err
	}
	kv := map[string]string{}
	for _, x := range strings.Split(string(b), "\n") {
		if k, v, ok := strings.Cut(x, "="); ok {
			kv[k] = v
		}
	}
	what := kv["What"]
	if uuid, ok := strings.CutPrefix(what, "/dev/disk/by-uuid/"); ok {
		what = l.Disks[uuid]
	}
	argv := []string{"mount", "-o", kv["Options"], what, kv["Where"]}
	if args[0] == "stop" {
		argv = []string{"umount", kv["Where"]}
	}
	if out, err := exec.Command(argv[0], argv[1:]...).CombinedOutput(); err != nil {
		return "", fmt.Errorf("%v: %s", argv, out)
	}
	return "", nil
}
