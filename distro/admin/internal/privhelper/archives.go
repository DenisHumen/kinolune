// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"errors"
	"os"
	"slices"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Media archives of disks of different sizes (DIST-023).
const (
	OpArchives      = "archives"
	OpArchiveCreate = "archive_create"
	// OpArchiveAdd gives the archive one more disk; OpArchiveReplace puts one
	// in place of the disk Slot and brings its files back.
	OpArchiveAdd     = "archive_add"
	OpArchiveReplace = "archive_replace"
	OpArchiveTitle   = "archive_title"
	// OpArchiveSync protects new files now; with Erase also when many files are
	// gone, which cannot be brought back after that.
	OpArchiveSync = "archive_sync"
	// OpArchiveDetach forgets the archive, OpArchiveErase makes its disks empty.
	OpArchiveDetach = "archive_detach"
	OpArchiveErase  = "archive_erase"
	OpArchiveFound  = "archive_found"
	OpArchiveAttach = "archive_attach"
)

var archiveOps = []string{OpArchives, OpArchiveCreate, OpArchiveAdd, OpArchiveReplace, OpArchiveTitle, OpArchiveSync,
	OpArchiveDetach, OpArchiveErase, OpArchiveFound, OpArchiveAttach}

func (h *Helper) archives() *archive.Manager {
	p := h.Archive
	if p == (archive.Paths{}) {
		p = archive.DefaultPaths
	}
	return &archive.Manager{Run: h.Run, Paths: p, Chown: h.lchown}
}

// isArchive: a pool of this name would be the same folder of the media.
func (h *Helper) isArchive(name string) bool {
	_, ok := archive.Get(h.archives().Paths, name)
	return ok
}

func (h *Helper) archiveStates(ctx context.Context) []archive.Status {
	m := h.archives()
	out := []archive.Status{}
	for _, a := range archive.List(m.Paths) {
		out = append(out, m.Status(ctx, a))
	}
	return out
}

func (h *Helper) archiveOp(ctx context.Context, req Request) (resp Response, err error) {
	m := h.archives()
	switch req.Op {
	case OpArchives:
		resp.Archives = h.archiveStates(ctx)
		return resp, nil
	case OpArchiveFound:
		err = h.storageLocked(func() error { resp.FoundArchives, err = m.Find(ctx); return err })
		return resp, err
	}
	if err := storage.ValidName(req.Pool); err != nil {
		return resp, fail(CodeBadRequest, "%v", err)
	}
	a, known := archive.Get(m.Paths, req.Pool)
	if fresh := req.Op == OpArchiveCreate || req.Op == OpArchiveAttach; !fresh && !known {
		return resp, fail(CodeNotFound, "no archive %q", req.Pool)
	} else if fresh && (known || slices.ContainsFunc(storage.List(h.Storage), func(p storage.Pool) bool { return p.Name == req.Pool })) {
		// Both would be the same folder of the media.
		return resp, fail(CodeConflict, "name_taken")
	}
	if storage.ValidTitle(req.Title) != nil {
		return resp, fail(CodeBadRequest, "title")
	}
	// The name and an ordinary sync harm nothing.
	if req.Op != OpArchiveTitle && (req.Op != OpArchiveSync || req.Erase) {
		if err := h.verifyAdmin(req); err != nil {
			return resp, err
		}
	}
	h.log().Info(req.Op, "archive", req.Pool, "disks", req.Disks, "slot", req.Slot, "actor", req.Actor)
	err = h.storageLocked(func() error {
		var disks []storage.Disk
		switch req.Op {
		case OpArchiveCreate, OpArchiveAdd, OpArchiveReplace:
			if disks, err = h.freeDisks(ctx, req); err != nil {
				return err
			}
			if req.Op != OpArchiveCreate && len(disks) != 1 {
				return fail(CodeBadRequest, "one disk expected")
			}
		}
		switch req.Op {
		case OpArchiveCreate:
			_, err := m.Create(ctx, req.Pool, req.Title, disks)
			return err
		case OpArchiveAdd:
			return m.Add(ctx, req.Pool, disks[0])
		case OpArchiveReplace:
			return m.Replace(ctx, req.Pool, req.Slot, disks[0])
		case OpArchiveTitle:
			return m.SetTitle(ctx, req.Pool, req.Title)
		case OpArchiveSync:
			job := archive.JobSync
			if req.Erase {
				job = archive.JobSyncAnyway
			}
			return m.Start(ctx, a, job)
		case OpArchiveDetach, OpArchiveErase:
			return h.quiet(ctx, func() error { return m.TakeOff(ctx, req.Pool, req.Op == OpArchiveErase) })
		case OpArchiveAttach:
			return m.BringIn(ctx, req.UUID, req.Pool)
		}
		return fail(CodeBadRequest, "unknown operation %q", req.Op)
	})
	if refused := (*storage.RefusedError)(nil); errors.As(err, &refused) {
		return resp, fail(CodeConflict, "%s", refused.Code)
	}
	if errors.Is(err, storage.ErrInUse) {
		return resp, fail(CodeConflict, "in_use")
	}
	if known := (*opError)(nil); err != nil && !errors.As(err, &known) {
		h.log().Error(req.Op, "archive", req.Pool, "err", err)
		return resp, fail(CodeFailed, "%v", err)
	}
	if err == nil {
		resp.Archives = h.archiveStates(ctx)
	}
	return resp, err
}

// ArchiveJob is a job of an archive, in its own unit.
func (h *Helper) ArchiveJob(ctx context.Context, name, job string) error {
	if err := storage.ValidName(name); err != nil {
		return err
	}
	return h.archives().Do(ctx, name, job)
}

// ArchivesNightly starts the nightly jobs. The state is where only root writes.
func (h *Helper) ArchivesNightly(ctx context.Context) error {
	if _, err := os.Stat(h.archives().Paths.Conf); err != nil {
		return nil // no archives
	}
	return h.archives().Nightly(ctx)
}
