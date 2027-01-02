// SPDX-License-Identifier: MPL-2.0

package server

import (
	"cmp"
	"net/http"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// ask a helper of DIST-027. password "" for what needs none: the helper
// itself decides and refuses.
func (s *Server) ask(w http.ResponseWriter, r *http.Request, sess *auth.Session, h Accounts, req privhelper.Request, withPassword bool) (privhelper.Response, bool) {
	if h == nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "not available")
		return privhelper.Response{}, false
	}
	// Repositories on slow links, large folders: longer than others wait.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(6 * time.Minute))
	if withPassword {
		return s.doWith(w, r, sess, h, req)
	}
	resp, err := h.Do(r.Context(), req)
	if r.Method != http.MethodGet {
		target := req.Pool
		if req.App != nil {
			target = cmp.Or(req.App.ID, req.App.Pool)
		}
		s.audit(r, sess, req.Op, err, "target", target)
	}
	if err != nil {
		s.accountsError(w, r, sess, err)
		return resp, false
	}
	s.remember(resp)
	return resp, true
}

// --- versions of files -------------------------------------------------------------------

func (s *Server) snapshots(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpSnapshots}, false)
	if !ok {
		return
	}
	out := resp.Snapshots
	if out == nil {
		out = []snapshots.Subvolume{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"subvolumes": out})
}

type snapshotBody struct {
	Pool          string `json:"pool"`
	Subvolume     string `json:"subvolume"`
	Snapshot      string `json:"snapshot"`
	Path          string `json:"path"`
	Replace       bool   `json:"replace"`
	AdminPassword string `json:"admin_password"`
}

func (b snapshotBody) request(op string) privhelper.Request {
	return privhelper.Request{Op: op, Pool: b.Pool, Replace: b.Replace, ActorPassword: b.AdminPassword,
		SnapshotRef: privhelper.SnapshotRef{Subvolume: b.Subvolume, Snapshot: b.Snapshot, Path: b.Path}}
}

func pathSnapshot(r *http.Request) snapshotBody {
	return snapshotBody{Pool: r.PathValue("pool"), Subvolume: r.PathValue("subvolume"), Snapshot: r.PathValue("id")}
}

func (s *Server) createSnapshot(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b snapshotBody
	if !readJSON(w, r, &b) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Storage, b.request(privhelper.OpSnapshotCreate), false); ok {
		writeJSON(w, http.StatusCreated, map[string]string{"id": resp.Done})
	}
}

type passwordBody struct {
	AdminPassword string `json:"admin_password"`
}

func (s *Server) deleteSnapshot(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var p passwordBody
	if !readJSON(w, r, &p) {
		return
	}
	b := pathSnapshot(r)
	b.AdminPassword = p.AdminPassword
	if _, ok := s.ask(w, r, sess, s.Storage, b.request(privhelper.OpSnapshotDelete), true); ok {
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) snapshotPolicy(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var p struct {
		snapshots.Policy
		AdminPassword string `json:"admin_password"`
	}
	if !readJSON(w, r, &p) {
		return
	}
	b := pathSnapshot(r)
	b.AdminPassword = p.AdminPassword
	req := b.request(privhelper.OpSnapshotPolicy)
	req.Policy = &p.Policy
	if _, ok := s.ask(w, r, sess, s.Storage, req, true); ok {
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) snapshotResume(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var p passwordBody
	if !readJSON(w, r, &p) {
		return
	}
	b := pathSnapshot(r)
	b.AdminPassword = p.AdminPassword
	if _, ok := s.ask(w, r, sess, s.Storage, b.request(privhelper.OpSnapshotResume), true); ok {
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) snapshotFiles(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	b := pathSnapshot(r)
	b.Path = r.URL.Query().Get("path")
	if resp, ok := s.ask(w, r, sess, s.Storage, b.request(privhelper.OpSnapshotFiles), false); ok {
		writeJSON(w, http.StatusOK, resp.Files)
	}
}

func (s *Server) restoreFile(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b snapshotBody
	if !readJSON(w, r, &b) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Storage, b.request(privhelper.OpSnapshotRestore), b.Replace); ok {
		out := map[string]string{"path": resp.Done}
		if resp.Kept != "" {
			out["kept"] = resp.Kept
		}
		writeJSON(w, http.StatusOK, out)
	}
}

func (s *Server) rollbackSubvolume(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b snapshotBody
	if !readJSON(w, r, &b) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Storage, b.request(privhelper.OpSnapshotRollback), true); ok {
		writeJSON(w, http.StatusOK, map[string]string{"saved": resp.Done})
	}
}

// --- backups -----------------------------------------------------------------------------

func (s *Server) backups(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackups}, false); ok {
		if resp.Backups != nil {
			s.rememberCopies(resp.Backups)
		}
		writeJSON(w, http.StatusOK, resp.Backups)
	}
}

// BackupDisk is a filesystem copies can go to.
type BackupDisk struct {
	UUID      string `json:"uuid"`
	Device    string `json:"device"`
	Model     string `json:"model"`
	Label     string `json:"label,omitempty"`
	FSType    string `json:"fs_type"`
	Size      uint64 `json:"size"`
	Removable bool   `json:"removable"`
	// Mounted: unmount it first.
	Mounted bool `json:"mounted"`
}

var backupFS = []string{"btrfs", "ext4", "xfs", "exfat", "vfat", "ntfs"}

func backupDisksOf(rep system.DiskReport, pools []storage.Pool) []BackupDisk {
	out := []BackupDisk{}
	for _, d := range rep.Drives {
		if d.System {
			continue
		}
		for _, b := range d.Blocks {
			if b.UUID == "" || b.ReadOnly || !slices.Contains(backupFS, b.FSType) ||
				slices.ContainsFunc(pools, func(p storage.Pool) bool { return p.UUID == b.UUID }) {
				continue
			}
			out = append(out, BackupDisk{UUID: b.UUID, Device: b.Device, Model: d.Model, Label: b.Label, FSType: b.FSType,
				Size: b.Size, Removable: d.Removable, Mounted: len(b.MountPoints) > 0})
		}
	}
	return out
}

// backupDisks is GET /api/v1/backups/disks: ready ones, and whole free disks
// that can be formatted.
func (s *Server) backupDisks(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	rep, err := s.listDisks(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	pools := storage.List(storage.DefaultPaths)
	free := freeDrives(rep, s.takenDisks(r), true)
	if free == nil {
		free = []StorageCandidate{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"disks": backupDisksOf(rep, pools), "free": free})
}

func (s *Server) formatBackupDisk(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b struct {
		Disk          string `json:"disk"`
		EraseCopies   bool   `json:"erase_copies"`
		AdminPassword string `json:"admin_password"`
	}
	if !readJSON(w, r, &b) {
		return
	}
	rep, err := s.listDisks(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	free := freeDrives(rep, s.takenDisks(r), true)
	i := slices.IndexFunc(free, func(c StorageCandidate) bool { return c.ID == b.Disk })
	if i < 0 {
		writeError(w, http.StatusBadRequest, "bad_request", "this disk cannot be formatted")
		return
	}
	resp, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpBackupFormat, ActorPassword: b.AdminPassword,
		Disks: []string{free[i].Device}, EraseCopies: b.EraseCopies}, true)
	if ok {
		writeJSON(w, http.StatusOK, map[string]string{"uuid": resp.Done})
	}
}

func (s *Server) scanBackupDisk(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b struct {
		Disk string `json:"disk"`
	}
	if !readJSON(w, r, &b) {
		return
	}
	resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupScan, Backup: &privhelper.BackupRequest{Disk: b.Disk}}, false)
	if !ok {
		return
	}
	folders := resp.Folders
	if folders == nil {
		folders = []string{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"folders": folders})
}

// backupHost is POST /api/v1/backups/host: the key of another NAS, to be
// compared by the owner, and ours to put there.
func (s *Server) backupHost(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b struct {
		Host string `json:"host"`
		Port int    `json:"port"`
	}
	if !readJSON(w, r, &b) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupHost,
		Backup: &privhelper.BackupRequest{Host: b.Host, Port: b.Port}}, false); ok {
		writeJSON(w, http.StatusOK, resp.Host)
	}
}

type targetBody struct {
	backup.Spec
	backup.Secret
	RecoveryKey   string `json:"recovery_key"`
	AdminPassword string `json:"admin_password"`
}

func (b targetBody) request(op, id string) privhelper.Request {
	return privhelper.Request{Op: op, ActorPassword: b.AdminPassword,
		Backup: &privhelper.BackupRequest{ID: id, Spec: &b.Spec, Secret: &b.Secret, Key: b.RecoveryKey}}
}

func (s *Server) createBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b targetBody
	if !readJSON(w, r, &b) {
		return
	}
	b.RecoveryKey = ""
	if resp, ok := s.ask(w, r, sess, s.Backups, b.request(privhelper.OpBackupCreate, ""), true); ok {
		s.forgetCopies()
		// The key is shown once: it is neither logged nor kept.
		writeJSON(w, http.StatusCreated, map[string]any{"target": resp.Backup, "recovery_key": resp.RecoveryKey})
	}
}

func (s *Server) connectBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b targetBody
	if !readJSON(w, r, &b) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Backups, b.request(privhelper.OpBackupConnect, ""), true); ok {
		s.forgetCopies()
		writeJSON(w, http.StatusCreated, map[string]any{"target": resp.Backup})
	}
}

func (s *Server) changeBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b targetBody
	if !readJSON(w, r, &b) {
		return
	}
	if _, ok := s.ask(w, r, sess, s.Backups, b.request(privhelper.OpBackupChange, r.PathValue("id")), true); ok {
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) deleteBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var p passwordBody
	if !readJSON(w, r, &p) {
		return
	}
	if _, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupDelete, ActorPassword: p.AdminPassword,
		Backup: &privhelper.BackupRequest{ID: r.PathValue("id")}}, true); ok {
		s.forgetCopies()
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) confirmBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b struct {
		Group string `json:"group"`
	}
	if !readJSON(w, r, &b) {
		return
	}
	if _, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupConfirm,
		Backup: &privhelper.BackupRequest{ID: r.PathValue("id"), Key: b.Group}}, false); ok {
		w.WriteHeader(http.StatusNoContent)
	}
}

func (s *Server) runBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if _, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupRun,
		Backup: &privhelper.BackupRequest{ID: r.PathValue("id")}}, false); ok {
		w.WriteHeader(http.StatusAccepted)
	}
}

func (s *Server) stopBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if _, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupStop,
		Backup: &privhelper.BackupRequest{ID: r.PathValue("id")}}, false); ok {
		w.WriteHeader(http.StatusAccepted)
	}
}

func (s *Server) renewBackupKey(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var p passwordBody
	if !readJSON(w, r, &p) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupRenew, ActorPassword: p.AdminPassword,
		Backup: &privhelper.BackupRequest{ID: r.PathValue("id")}}, true); ok {
		writeJSON(w, http.StatusOK, map[string]string{"recovery_key": resp.RecoveryKey})
	}
}

func (s *Server) inspectCopy(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupInspect,
		Backup: &privhelper.BackupRequest{ID: r.PathValue("id"), Copy: r.PathValue("copy")}}, false); ok {
		writeJSON(w, http.StatusOK, resp.Inspection)
	}
}

func (s *Server) restoreBackup(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var b struct {
		Target        string `json:"target"`
		Copy          string `json:"copy"`
		Source        string `json:"source"`
		Pool          string `json:"pool"`
		Subvolume     string `json:"subvolume"`
		AdminPassword string `json:"admin_password"`
	}
	if !readJSON(w, r, &b) {
		return
	}
	if resp, ok := s.ask(w, r, sess, s.Backups, privhelper.Request{Op: privhelper.OpBackupRestore, ActorPassword: b.AdminPassword,
		Backup: &privhelper.BackupRequest{Restore: &backup.Restore{Target: b.Target, Copy: b.Copy, Source: b.Source, Pool: b.Pool, Subvolume: b.Subvolume}}}, true); ok {
		writeJSON(w, http.StatusAccepted, resp.Restore)
	}
}
