// SPDX-License-Identifier: MPL-2.0

package storage

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// The storage on the disk of the system (DIST-077). A small computer has one
// disk: the installer keeps a part of it for files, and here that part becomes
// a pool like any other, with shared folders, apps, versions and copies. Only
// it cannot be taken off or erased: the computer starts from the same disk.

// systemKey marks such a pool in its mount unit: "open", or "encrypted" when
// the installer encrypted the disk (DIST-022). Its key belongs to the system
// then, not to the pool.
const systemKey = "X-KinoluneSystem="

// Why a pool on the system disk is not changed.
const (
	RefuseSystem     = "system_disk"      // it cannot go off this computer
	RefuseSystemOpen = "system_encrypted" // a new disk in it would not be encrypted
)

// AdoptSystem makes the filesystem uuid, a part of the system disk, the pool
// name. It is asked at every start: what is done already stays as it is.
func (c *Creator) AdoptSystem(ctx context.Context, uuid, name string, encrypted bool) (made bool, err error) {
	if err := ValidName(name); err != nil {
		return false, err
	}
	all := List(c.Paths)
	if uuid == "" || slices.ContainsFunc(all, func(x Pool) bool { return x.UUID == uuid }) {
		return false, nil
	}
	if slices.ContainsFunc(all, func(x Pool) bool { return x.Name == name }) {
		return false, fmt.Errorf("a pool named %q exists", name)
	}
	dev := "/dev/disk/by-uuid/" + uuid
	c.waitForUUID(ctx, uuid, nil)
	if err := c.furnish(ctx, dev, name); err != nil {
		return false, err
	}
	// The installer makes it with the layout of a pool of one disk.
	plan, err := Compute(GoalMaxSpace, []uint64{MinDiskSize})
	if err != nil {
		return false, err
	}
	return true, c.bringIn(ctx, Pool{Name: name, UUID: uuid, Layout: plan.Layout.Describe(), System: true, Encrypted: encrypted})
}

// furnish makes the subvolumes of a pool on dev, those that are not there yet.
func (c *Creator) furnish(ctx context.Context, dev, name string) (err error) {
	run := func(name string, args ...string) error {
		if out, err := c.Run.Run(ctx, "", name, args...); err != nil {
			return fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, strings.TrimSpace(out))
		}
		return nil
	}
	tmp := filepath.Join(c.Paths.Work, name)
	if err := os.MkdirAll(tmp, 0o700); err != nil {
		return err
	}
	if err := run("mount", "-o", "subvolid=5", dev, tmp); err != nil {
		return err
	}
	defer func() {
		if _, e := c.Run.Run(context.WithoutCancel(ctx), "", "umount", tmp); err == nil {
			err = e
		}
		_ = os.Remove(tmp)
	}()
	for _, sv := range Subvolumes {
		if _, err := os.Lstat(filepath.Join(tmp, sv)); err == nil {
			continue
		}
		if err := run("btrfs", "subvolume", "create", filepath.Join(tmp, sv)); err != nil {
			return err
		}
	}
	// The media subvolume as the media folder is: group alpha-users may
	// write, new files keep the group (setgid), like /var/srv/media.
	if st, err := os.Stat(c.Paths.Media); err == nil {
		if sys, ok := statOwner(st); ok && c.Chown != nil {
			_ = c.Chown(filepath.Join(tmp, "media"), sys.uid, sys.gid)
		}
		// Not its mode: with a storage the media folder itself may be closed.
		_ = os.Chmod(filepath.Join(tmp, "media"), 0o775|os.ModeSetgid)
	}
	// SELinux labels live on the filesystem (one superblock cannot be
	// mounted twice with different context= options): the subvolumes are
	// what Samba and the media server read; new files inherit the label.
	if err := run("chcon", "system_u:object_r:var_t:s0", tmp); err != nil {
		return err
	}
	for _, sv := range Subvolumes {
		if err := run("chcon", MediaContext, filepath.Join(tmp, sv)); err != nil {
			return err
		}
	}
	return nil
}
