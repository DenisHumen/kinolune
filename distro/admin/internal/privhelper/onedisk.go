// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// A computer with one disk (DIST-077): the installer makes a part of it for
// files and writes that down. At the start, before anything that shares files
// runs, the part becomes a storage, and the personal folders and the copies of
// Macs go into it.

// ownDisk is that part of the system disk, as install.json has it.
func (h *Helper) ownDisk() (uuid, name string, encrypted bool, err error) {
	var info struct {
		Disk struct {
			Encrypted bool `json:"encrypted"`
		} `json:"disk"`
		DataPool struct {
			Name string `json:"name"`
			UUID string `json:"uuid"`
		} `json:"data_pool"`
	}
	b, err := os.ReadFile(h.Paths.Install)
	if errors.Is(err, fs.ErrNotExist) {
		return "", "", false, nil
	}
	if err == nil {
		err = json.Unmarshal(b, &info)
	}
	return info.DataPool.UUID, info.DataPool.Name, info.Disk.Encrypted, err
}

// PlaceFiles is the job of kinolune-personal-folders.service. A part that fails
// leaves the rest as it would be without it.
func (h *Helper) PlaceFiles(ctx context.Context) error {
	m := h.SnapshotManager(ctx)
	uuid, name, encrypted, err := h.ownDisk()
	if err != nil {
		h.log().Error("what the installer wrote", "err", err)
	}
	if uuid != "" && err == nil {
		err = h.storageLocked(func() error {
			c := &storage.Creator{Run: h.Run, Paths: h.Storage, Chown: h.lchown}
			made, err := c.AdoptSystem(ctx, uuid, name, encrypted)
			if made {
				h.log().Info("the system disk has a storage", "pool", name, "encrypted", encrypted)
				err = errors.Join(err, m.Locked(ctx, func() error { return m.Ensure(ctx, name) }))
			}
			return err
		})
		if err != nil {
			h.log().Error("the storage on the system disk", "pool", name, "err", err)
		}
		m.Disk = filepath.Join(h.Storage.ByUUID, uuid)
		// The disk may be opened (crypttab) while this runs already (BUG-866).
		if e := storage.WaitForDisk(ctx, h.Run, h.Storage, uuid); e != nil {
			// Not made anew on the system's part, or the next start would find
			// two. What is written to /var meanwhile goes there then.
			return errors.Join(err, e)
		}
	}
	if e := m.MountUsers(ctx); e != nil {
		err = errors.Join(err, e)
	}
	return errors.Join(err, m.MountTimeMachine(ctx, h.Paths.TimeMachine))
}

// macsLimit is how many GiB the copies of one person may take in dir, on a
// disk of size bytes: a third of it, and less when more people have copies, so
// that all of them together do not fill it (BUG-869). Samba has one limit for
// the folders of all people. It is never below what somebody has already: a
// Mac would erase its old copies to get under it, or make no new ones.
func macsLimit(dir string, size uint64) uint64 {
	if size == 0 {
		return 0
	}
	var people, most uint64
	all, _ := os.ReadDir(dir)
	for _, e := range all {
		at := filepath.Join(dir, e.Name())
		in, _ := os.ReadDir(at)
		if len(in) == 0 {
			continue
		}
		people++
		var has uint64
		for _, c := range in {
			if c.IsDir() {
				has += copySize(filepath.Join(at, c.Name()))
			}
		}
		most = max(most, has)
	}
	return max(size/(max(people, 1)+2)>>30, (most+1<<30-1)>>30, 1)
}

// copySize is the size of the copy of a Mac as Samba counts it: a disk image
// in many files ("bands") of one size. There may be a hundred thousand, so only
// some are looked at. Nothing is opened but the folder: the files are people's.
func copySize(bundle string) uint64 {
	at := filepath.Join(bundle, "bands")
	if fi, err := os.Lstat(at); err != nil || !fi.IsDir() {
		return 0
	}
	bands, _ := os.ReadDir(at)
	var band uint64
	for _, b := range bands[:min(len(bands), 100)] {
		if fi, err := b.Info(); err == nil && fi.Mode().IsRegular() {
			band = max(band, uint64(fi.Size()))
		}
	}
	return band * uint64(len(bands))
}

// sambaConf renders s for this computer as it is now.
func (h *Helper) sambaConf(ctx context.Context, s samba.Settings) string {
	// A Mac that began a copy on the system's part would stay there for good:
	// without the disk for files there is no share for it (BUG-866).
	if uuid, _, _, err := h.ownDisk(); err == nil && uuid != "" && h.SnapshotManager(ctx).Unplaced(h.Paths.TimeMachine) {
		h.log().Error("no Time Machine: the disk for files is not in its place")
		s.TimeMachineOff = true
	}
	s.MacsLimit = macsLimit(h.Paths.TimeMachine, storage.Size(h.Paths.TimeMachine))
	return samba.Render(s)
}
