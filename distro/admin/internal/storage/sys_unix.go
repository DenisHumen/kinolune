// SPDX-License-Identifier: MPL-2.0

//go:build unix

package storage

import (
	"os"
	"path/filepath"
	"syscall"
)

type owner struct{ uid, gid int }

func statOwner(fi os.FileInfo) (owner, bool) {
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return owner{}, false
	}
	return owner{int(st.Uid), int(st.Gid)}, true
}

// Size of the filesystem that holds dir, 0 when it is not known.
func Size(dir string) uint64 {
	var fs syscall.Statfs_t
	if syscall.Statfs(dir, &fs) != nil {
		return 0
	}
	return fs.Blocks * uint64(fs.Bsize)
}

// Usage: size and free bytes of the filesystem mounted at dir, and whether
// something is mounted there (its device differs from its parent's).
func Usage(dir string) (size, free uint64, mounted bool) {
	var a, b syscall.Stat_t
	if syscall.Stat(dir, &a) != nil || syscall.Stat(filepath.Dir(dir), &b) != nil || a.Dev == b.Dev {
		return 0, 0, false
	}
	var fs syscall.Statfs_t
	if syscall.Statfs(dir, &fs) != nil {
		return 0, 0, true
	}
	bs := uint64(fs.Bsize)
	return fs.Blocks * bs, fs.Bavail * bs, true
}
