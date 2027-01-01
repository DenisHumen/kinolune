// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"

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
		if _, e := os.Stat(m.Disk); e != nil {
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
