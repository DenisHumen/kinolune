// SPDX-License-Identifier: MPL-2.0

package snapshots

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// The personal folders live on the system disk. To have versions, and to stay
// as they are when /var goes back with an older system (ADR-0174), they have
// a subvolume of their own beside @var:
//
//	@users            mounted at SystemDir
//	  users           the folders, seen at samba.UsersDir
//	  snapshots/users their versions, as on a pool
//
// UsersUnit mounts both at every boot and makes them where they are missing.
// Nothing is kept in /etc, so it works for any version of the system.
const (
	SystemDir   = "/var/srv/system"
	UsersUnit   = "kinolune-personal-folders.service"
	usersVolume = "@users"
)

// MountUsers mounts the personal folders, moving them out of /var first if
// they are still there. On a system disk without btrfs they stay in /var and
// have no versions.
func (m *Manager) MountUsers(ctx context.Context) error {
	if _, _, mounted := m.usage(m.Users); mounted {
		return nil
	}
	if err := os.MkdirAll(m.Users, 0o755); err != nil {
		return err
	}
	if _, _, mounted := m.usage(m.System); !mounted {
		out, err := m.run(ctx, "findmnt", "-n", "-v", "-o", "FSTYPE,SOURCE", "--target", m.Users)
		if err != nil {
			return err
		}
		f := strings.Fields(out)
		if len(f) != 2 || f[0] != "btrfs" {
			m.log().Info("the personal folders stay in /var: the system disk is not btrfs", "found", out)
			return nil
		}
		if err := m.mountSystem(ctx, f[1]); err != nil {
			return err
		}
	}
	live := filepath.Join(m.System, UsersSubvolume)
	if !exists(live) {
		if _, err := m.run(ctx, "btrfs", "subvolume", "create", live); err != nil {
			return err
		}
	}
	if err := m.Ensure(ctx, SystemPool); err != nil {
		return err
	}
	if selinux() {
		if _, err := m.run(ctx, "chcon", "-h", "system_u:object_r:samba_share_t:s0", m.System, live,
			filepath.Join(m.System, "snapshots"), filepath.Join(m.System, "snapshots", UsersSubvolume)); err != nil {
			return err
		}
	}
	if err := m.moveUsers(ctx, live); err != nil {
		return err
	}
	_, err := m.run(ctx, "mount", "--bind", live, m.Users)
	return err
}

// mountSystem mounts @users of the system disk, made if it is not there.
func (m *Manager) mountSystem(ctx context.Context, dev string) error {
	top, err := os.MkdirTemp("", "kinolune-system-")
	if err != nil {
		return err
	}
	defer os.Remove(top)
	if _, err := m.run(ctx, "mount", "-t", "btrfs", "-o", "subvolid=5", dev, top); err != nil {
		return err
	}
	if at := filepath.Join(top, usersVolume); !exists(at) {
		_, err = m.run(ctx, "btrfs", "subvolume", "create", at)
	}
	if _, e := m.run(context.WithoutCancel(ctx), "umount", top); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	if err := os.MkdirAll(m.System, 0o755); err != nil {
		return err
	}
	_, err = m.run(ctx, "mount", "-t", "btrfs", "-o", "noatime,compress=zstd:1,subvol=/"+usersVolume, dev, m.System)
	return err
}

// moveUsers takes over what lies in /var: everything at the first boot, and
// later what an older system wrote there. A file that is newer wins, and the
// state before is a version. The copy takes its place in one step, and the
// old place is emptied after that: cut off at any point, the next boot
// starts again and no file is lost or half there.
func (m *Manager) moveUsers(ctx context.Context, live string) error {
	old, err := os.ReadDir(m.Users)
	if err != nil || len(old) == 0 {
		return err
	}
	if here, err := os.ReadDir(live); err != nil {
		return err
	} else if len(here) > 0 {
		if _, err := m.Create(ctx, SystemPool, UsersSubvolume, false); err != nil {
			return err
		}
	}
	tmp := "." + UsersSubvolume + "-moving"
	stage := filepath.Join(m.System, tmp)
	if exists(stage) {
		if _, err := m.run(ctx, "btrfs", "subvolume", "delete", stage); err != nil {
			return err
		}
	}
	for _, c := range [][]string{
		{"btrfs", "subvolume", "snapshot", live, stage},
		{"cp", "-a", "-u", "--reflink=auto", m.Users + "/.", stage + "/"},
		{"btrfs", "filesystem", "sync", m.System},
	} {
		if _, err := m.run(ctx, c[0], c[1:]...); err != nil {
			return fmt.Errorf("the personal folders stay in /var: %w", err)
		}
	}
	root, err := os.OpenRoot(m.System)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := exchange(root, tmp, UsersSubvolume); err != nil {
		return err
	}
	if _, err := m.run(ctx, "btrfs", "filesystem", "sync", m.System); err != nil {
		return err
	}
	for _, e := range old {
		if err := os.RemoveAll(filepath.Join(m.Users, e.Name())); err != nil {
			return err
		}
	}
	m.log().Info("the personal folders have their own subvolume now", "people", len(old))
	if _, err := m.run(ctx, "btrfs", "subvolume", "delete", stage); err != nil {
		m.log().Warn("the state before stays until the next move", "path", stage, "err", err)
	}
	return nil
}
