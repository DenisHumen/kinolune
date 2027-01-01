// SPDX-License-Identifier: MPL-2.0

package apps

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

// openFolder without following a link anywhere on the way: people and other
// apps write in these folders, and a link there would lead a container to
// any place of the computer.
func openFolder(path string) (*os.File, error) {
	fd, err := unix.Openat2(unix.AT_FDCWD, path, &unix.OpenHow{
		Flags:   unix.O_PATH | unix.O_DIRECTORY | unix.O_CLOEXEC,
		Resolve: unix.RESOLVE_NO_SYMLINKS | unix.RESOLVE_NO_MAGICLINKS,
	})
	if err != nil {
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	return os.NewFile(uintptr(fd), path), nil
}

// OpenFolders puts the folders that an app was given where its containers
// take them from. It runs before every start of the app.
func (m *Manager) OpenFolders(_ context.Context, id string) error {
	a, err := m.Load(id)
	if err != nil {
		return err
	}
	if !m.there(a.Pool) {
		return fmt.Errorf("the pool %s is not mounted", a.Pool)
	}
	if fi, err := os.Lstat(m.Render.Dir(a.Pool, id)); err != nil || !fi.IsDir() {
		return fmt.Errorf("the data of %s is not on the pool %s", id, a.Pool)
	}
	m.CloseFolders(id)
	write := map[string]bool{}
	for _, s := range a.Services {
		for _, x := range s.Mounts {
			write[x.Folder] = write[x.Folder] || x.Write
		}
	}
	for n, folder := range a.Folders() {
		if !m.Roots.Allowed(folder) {
			return fmt.Errorf("%s may not be given to an app", folder)
		}
		if err := bind(folder, m.Render.FolderAt(id, n), write[folder]); err != nil {
			m.CloseFolders(id)
			return err
		}
	}
	// Its own data too: a disk of another computer may have a link there.
	for _, name := range a.DataDirs() {
		if err := bind(filepath.Join(m.Render.Dir(a.Pool, id), name), m.Render.DataAt(id, name), true); err != nil {
			m.CloseFolders(id)
			return err
		}
	}
	return nil
}

// labelled for containers.
func labelled(at string) bool {
	b := make([]byte, 256)
	n, err := unix.Lgetxattr(at, "security.selinux", b)
	return err == nil && strings.Contains(string(b[:n]), ":container_file_t:")
}

func bind(folder, at string, write bool) error {
	f, err := openFolder(folder)
	if err != nil {
		return err
	}
	defer f.Close()
	var st unix.Statfs_t
	if err := unix.Fstatfs(int(f.Fd()), &st); err != nil {
		return err
	}
	// Root in a container can make a file of root's with setuid. Where the
	// disk is mounted with nosuid it means nothing.
	if write && st.Flags&unix.ST_NOSUID == 0 {
		return fmt.Errorf("%s is on a disk with programs, an app may only read there", folder)
	}
	if err := os.MkdirAll(at, 0o700); err != nil {
		return err
	}
	if err := unix.Mount("/proc/self/fd/"+strconv.Itoa(int(f.Fd())), at, "", unix.MS_BIND, ""); err != nil {
		return fmt.Errorf("mount %s: %w", folder, err)
	}
	flags := uintptr(unix.MS_BIND | unix.MS_REMOUNT | unix.MS_NOSUID | unix.MS_NODEV)
	if st.Flags&unix.ST_NOATIME != 0 {
		flags |= unix.MS_NOATIME
	}
	if !write {
		flags |= unix.MS_RDONLY
	}
	if err := unix.Mount("", at, "", flags, ""); err != nil {
		_ = unix.Unmount(at, unix.MNT_DETACH)
		return fmt.Errorf("mount %s: %w", folder, err)
	}
	return nil
}

// CloseFolders of an app that has stopped.
func (m *Manager) CloseFolders(id string) {
	if !ValidID(id) {
		return
	}
	dir := filepath.Join(m.Render.Folders, id)
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		at := filepath.Join(dir, e.Name())
		for unix.Unmount(at, unix.MNT_DETACH) == nil {
		}
		// Not RemoveAll: if something is still mounted there, its files stay.
		if err := os.Remove(at); err != nil && !errors.Is(err, os.ErrNotExist) {
			m.log().Warn("a folder of an app stays", "at", at, "err", err)
		}
	}
	_ = os.Remove(dir)
}
