// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"path/filepath"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
)

// Operations on versions of files and backups (DIST-027). What deletes or
// replaces something, or changes where copies go, needs an administrator's
// password; what only adds (a snapshot, a copy, a file beside) does not.
const (
	OpSnapshots        = "snapshots"
	OpSnapshotCreate   = "snapshot_create"
	OpSnapshotDelete   = "snapshot_delete"   // password
	OpSnapshotPolicy   = "snapshot_policy"   // password
	OpSnapshotResume   = "snapshot_resume"   // password
	OpSnapshotRollback = "snapshot_rollback" // password
	OpSnapshotFiles    = "snapshot_files"
	OpSnapshotRestore  = "snapshot_restore" // password with replace
	// OpBackupFormat makes a disk ready for copies: erases it (password).
	OpBackupFormat = "backup_format"

	OpBackups       = "backups"
	OpBackupCreate  = "backup_create"  // password
	OpBackupConnect = "backup_connect" // password
	OpBackupChange  = "backup_change"  // password
	OpBackupDelete  = "backup_delete"  // password
	OpBackupRenew   = "backup_renew"   // password
	OpBackupRestore = "backup_restore" // password
	OpBackupConfirm = "backup_confirm"
	OpBackupRun     = "backup_run"
	OpBackupStop    = "backup_stop"
	OpBackupScan    = "backup_scan"
	OpBackupHost    = "backup_host"
	OpBackupInspect = "backup_inspect"
)

// SnapshotOps are done by the storage helper: it reaches the disks and has
// no network.
var SnapshotOps = []string{OpSnapshots, OpSnapshotCreate, OpSnapshotDelete, OpSnapshotPolicy, OpSnapshotResume,
	OpSnapshotRollback, OpSnapshotFiles, OpSnapshotRestore, OpBackupFormat}

// BackupOps are done by the backup helper: it has the network and may not
// open disks.
var BackupOps = []string{OpBackups, OpBackupCreate, OpBackupConnect, OpBackupChange, OpBackupDelete, OpBackupRenew,
	OpBackupRestore, OpBackupConfirm, OpBackupRun, OpBackupStop, OpBackupScan, OpBackupHost, OpBackupInspect}

// needPassword of the acting administrator, checked here with PAM.
func needPassword(req Request) bool {
	switch req.Op {
	case OpSnapshotDelete, OpSnapshotPolicy, OpSnapshotResume, OpSnapshotRollback, OpBackupFormat,
		OpBackupCreate, OpBackupConnect, OpBackupChange, OpBackupDelete, OpBackupRenew, OpBackupRestore:
		return true
	case OpSnapshotRestore:
		return req.Replace
	case OpFolderDelete, OpAppRemove:
		return req.Erase
	case OpAppSecrets:
		return true
	}
	return false
}

// SnapshotRef names a version, or a file in it.
type SnapshotRef struct {
	Subvolume string            `json:"subvolume,omitempty"`
	Snapshot  string            `json:"snapshot,omitempty"`
	Path      string            `json:"path,omitempty"`
	Policy    *snapshots.Policy `json:"policy,omitempty"`
}

// BackupRequest are the arguments of BackupOps.
type BackupRequest struct {
	ID     string         `json:"id,omitempty"`
	Spec   *backup.Spec   `json:"spec,omitempty"`
	Secret *backup.Secret `json:"secret,omitempty"`
	// Key: the recovery key (connect) or its last group (confirm).
	Key     string          `json:"key,omitempty"`
	Disk    string          `json:"disk,omitempty"`
	Host    string          `json:"host,omitempty"`
	Port    int             `json:"port,omitempty"`
	Copy    string          `json:"copy,omitempty"`
	Restore *backup.Restore `json:"restore,omitempty"`
}

// BackupState is what the page shows.
type BackupState struct {
	Targets  []backup.View    `json:"targets"`
	Restores []backup.Restore `json:"restores"`
	Sources  []string         `json:"sources"`
	NAS      string           `json:"nas"`
}

// notices of the maintenance jobs go to the store and out to ntfy.
func notices(ctx context.Context, log *slog.Logger) snapshots.Notices {
	store := &notify.Store{Dir: notify.DefaultDir}
	ctx = context.WithoutCancel(ctx)
	return snapshots.Notices{
		Raise: func(n notify.Notice) {
			if err := notify.Raise(ctx, store, n, log); err != nil {
				log.Error("notice", "err", err)
			}
		},
		Resolve: func(key string) {
			if err := store.Resolve(key); err != nil {
				log.Error("notice", "err", err)
			}
		},
	}
}

// SnapshotManager of the real system.
func (h *Helper) SnapshotManager(ctx context.Context) *snapshots.Manager {
	if h.Snapshots != nil {
		return h.Snapshots
	}
	return &snapshots.Manager{Run: h.Run, Paths: h.Storage, Dir: snapshots.DefaultDir, System: snapshots.SystemDir, Users: samba.UsersDir, Log: h.log(), Notices: notices(ctx, h.log())}
}

// BackupManager of the real system.
func (h *Helper) BackupManager(ctx context.Context) *backup.Manager {
	if h.Backups != nil {
		return h.Backups
	}
	s := h.SnapshotManager(ctx)
	return backup.New(h.Run, s, s.Notices, h.log())
}

func (h *Helper) snapshotOp(ctx context.Context, req Request) (resp Response, err error) {
	m := h.SnapshotManager(ctx)
	switch req.Op {
	case OpSnapshots:
		resp.Snapshots = m.List()
	case OpSnapshotCreate:
		// Asked for by the owner, who has seen the notice if the date is in doubt.
		if err = m.AcceptClock(); err == nil {
			err = m.Locked(ctx, func() (err error) { resp.Done, err = m.Create(ctx, req.Pool, req.Subvolume, true); return err })
		}
	case OpSnapshotDelete:
		err = m.Locked(ctx, func() error { return m.Delete(ctx, req.Pool, req.Subvolume, req.Snapshot) })
	case OpSnapshotPolicy:
		if req.Policy == nil {
			return resp, fail(CodeBadRequest, "policy missing")
		}
		err = m.Locked(ctx, func() error { return m.SetPolicy(req.Pool, req.Subvolume, *req.Policy) })
	case OpSnapshotResume:
		if err := storage.ValidName(req.Pool); err != nil && req.Pool != snapshots.SystemPool {
			return resp, fail(CodeBadRequest, "%v", err)
		}
		err = m.Locked(ctx, func() error { return m.Resume(req.Pool) })
	case OpSnapshotRollback:
		err = m.Locked(ctx, func() (err error) {
			if req.Pool != snapshots.SystemPool {
				// A container would go on writing into the state that goes away,
				// and nobody would see it (BUG-924).
				back, err := h.appsOffFolder(ctx, filepath.Join(h.Storage.Pools, req.Pool, req.Subvolume), appPatience)
				defer back()
				if err != nil {
					return err
				}
			}
			resp.Done, err = m.Rollback(ctx, req.Pool, req.Subvolume, req.Snapshot)
			return err
		})
	case OpSnapshotFiles:
		var l snapshots.Listing
		if l, err = m.Browse(req.Pool, req.Subvolume, req.Snapshot, req.Path); err == nil {
			resp.Files = &l
		}
	case OpSnapshotRestore:
		err = m.Locked(ctx, func() (err error) {
			resp.Done, resp.Kept, err = m.Restore(ctx, req.Pool, req.Subvolume, req.Snapshot, req.Path, req.Replace)
			return err
		})
	case OpBackupFormat:
		err = h.storageLocked(func() (err error) { resp.Done, err = h.formatBackupDisk(ctx, req); return err })
	}
	return resp, coded(err)
}

// freeDisks are the disks of req, checked as root to be free to erase. The
// disk of a backup is not mounted between copies and looks free: a configured
// one is refused, and one we formatted for copies (of a NAS that is gone,
// perhaps) is erased only when that was asked for in so many words.
func (h *Helper) freeDisks(ctx context.Context, req Request) ([]storage.Disk, error) {
	taken := map[string]string{}
	for u := range storage.PoolUUIDs(h.Storage) {
		taken[u] = "belongs to a pool"
	}
	for u := range archive.UUIDs(h.archives().Paths) {
		taken[u] = "belongs to an archive"
	}
	for _, t := range h.BackupManager(ctx).Targets() {
		if t.Disk != "" {
			taken[t.Disk] = fmt.Sprintf("holds the copies of backup %q: remove the backup from the list first", t.Name)
		}
	}
	if req.Op == OpDiskErase && len(req.Disks) == 1 {
		if err := storage.LetGo(ctx, h.Run, h.Storage, req.Disks[0], taken); err != nil {
			return nil, fail(CodeConflict, "%v", err)
		}
	}
	disks, err := storage.CheckDisks(ctx, h.Run, req.Disks, taken)
	if err != nil {
		return nil, fail(CodeConflict, "%v", err)
	}
	for _, d := range disks {
		if d.Copies && !req.EraseCopies {
			return nil, fail(CodeConflict, "%s holds backup copies of Kinolune", d.Path)
		}
	}
	return disks, nil
}

// formatBackupDisk erases a whole free disk and makes one filesystem on it.
func (h *Helper) formatBackupDisk(ctx context.Context, req Request) (string, error) {
	disks, err := h.freeDisks(ctx, req)
	if err != nil {
		return "", err
	}
	if len(disks) != 1 {
		return "", fail(CodeBadRequest, "one disk expected")
	}
	h.log().Info("formatting a backup disk", "disk", disks[0].Path, "actor", req.Actor)
	for _, c := range [][]string{
		{"wipefs", "-a", disks[0].Path},
		{"mkfs.btrfs", "-f", "-K", "-L", storage.CopiesLabel, disks[0].Path},
	} {
		if _, err := h.Run.Run(ctx, "", c[0], c[1:]...); err != nil {
			return "", err
		}
	}
	uuid, err := storage.NewFilesystem(ctx, h.Run, h.Storage, disks[0].Path)
	if err != nil {
		return "", fail(CodeFailed, "%v", err)
	}
	return uuid, nil
}

func (h *Helper) backupOp(ctx context.Context, req Request) (resp Response, err error) {
	m := h.BackupManager(ctx)
	b := req.Backup
	if b == nil {
		b = &BackupRequest{}
	}
	sec := backup.Secret{}
	if b.Secret != nil {
		sec = *b.Secret
	}
	if b.Spec == nil && (req.Op == OpBackupCreate || req.Op == OpBackupConnect || req.Op == OpBackupChange) {
		return resp, fail(CodeBadRequest, "spec missing")
	}
	switch req.Op {
	case OpBackups:
		resp.Backups = &BackupState{Targets: m.Views(), Restores: m.Restores(), Sources: m.Sources(), NAS: m.NASName()}
	case OpBackupCreate:
		var v backup.View
		if v, resp.RecoveryKey, err = m.Create(ctx, *b.Spec, sec); err == nil {
			resp.Backup = &v
		}
	case OpBackupConnect:
		var v backup.View
		if v, err = m.Connect(ctx, *b.Spec, sec, b.Key); err == nil {
			resp.Backup = &v
		}
	case OpBackupChange:
		err = m.Change(b.ID, b.Spec.Sources, b.Spec.Every, b.Spec.At, b.Spec.Enabled)
	case OpBackupDelete:
		err = m.Delete(ctx, b.ID)
	case OpBackupRenew:
		resp.RecoveryKey, err = m.Renew(ctx, b.ID)
	case OpBackupConfirm:
		err = m.Confirm(ctx, b.ID, b.Key)
	case OpBackupRun:
		err = m.Start(ctx, b.ID)
	case OpBackupStop:
		err = m.Stop(ctx, b.ID)
	case OpBackupScan:
		resp.Folders, err = m.Scan(ctx, b.Disk)
	case OpBackupHost:
		var o backup.OtherHost
		if o, err = m.LookAt(ctx, b.Host, b.Port); err == nil {
			resp.Host = &o
		}
	case OpBackupInspect:
		var in backup.Inspection
		if in, err = m.Inspect(ctx, b.ID, b.Copy); err == nil {
			resp.Inspection = &in
		}
	case OpBackupRestore:
		if b.Restore == nil {
			return resp, fail(CodeBadRequest, "restore missing")
		}
		r := *b.Restore
		if r, err = m.StartRestore(ctx, backup.Restore{Target: r.Target, Copy: r.Copy, Source: r.Source, Pool: r.Pool, Subvolume: r.Subvolume}); err == nil {
			resp.Restore = &r
		}
	}
	return resp, coded(err)
}

// coded gives an error of the managers its response code. A failure of a
// place for copies starts with its own code ("auth: …"), for the page.
func coded(err error) error {
	var oe *opError
	switch {
	case err == nil || errors.As(err, &oe):
		return err
	case errors.Is(err, snapshots.ErrInvalid):
		return fail(CodeBadRequest, "%v", err)
	case errors.Is(err, snapshots.ErrNotFound):
		return fail(CodeNotFound, "%v", err)
	case errors.Is(err, snapshots.ErrBusy), errors.Is(err, backup.ErrExists):
		return fail(CodeConflict, "%v", err)
	}
	if c := backup.ErrorCode(err); c != backup.FailOther {
		return fail(CodePlace, "%s: %v", c, err)
	}
	return err
}
