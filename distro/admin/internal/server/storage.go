// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// StorageCandidate is a disk a pool may be built on.
type StorageCandidate struct {
	ID     string `json:"id"`
	Device string `json:"device"`
	Model  string `json:"model"`
	Size   uint64 `json:"size"`
	// Health of the disk (SMART), warnings included.
	Health system.Health `json:"health"`
	// HasData: it has partitions or a filesystem now; the pool erases them.
	HasData bool `json:"has_data"`
	// Labels of its filesystems. Copies: one we formatted for backups, so
	// erasing it asks once more (erase_copies).
	Labels []string `json:"labels,omitempty"`
	Copies bool     `json:"copies"`
}

// takenDisks: filesystems of the pools and of the configured backups. The
// disk of a backup is mounted only during a copy and would look free. The
// helper refuses it whatever is said here, so without its answer the list is
// only less exact.
func (s *Server) takenDisks(r *http.Request) map[string]bool {
	out := s.takenByPools()
	if s.Backups == nil {
		return out
	}
	ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
	defer cancel()
	resp, err := s.Backups.Do(ctx, privhelper.Request{Op: privhelper.OpBackups})
	if err != nil || resp.Backups == nil {
		s.log().Warn("disks of the backups", "err", err)
		return out
	}
	for _, d := range s.rememberCopies(resp.Backups) {
		out[d] = true
	}
	return out
}

// copiesFresh: how long the disks of the backups are remembered.
const copiesFresh = time.Minute

// rememberCopies keeps the disks that the backup helper has told and returns
// them.
func (s *Server) rememberCopies(b *privhelper.BackupState) []string {
	disks := []string{}
	for _, t := range b.Targets {
		if t.Disk != "" {
			disks = append(disks, t.Disk)
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.copies, s.copiesAt = disks, s.now()
	return disks
}

// forgetCopies after a backup was added or removed.
func (s *Server) forgetCopies() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.copies = nil
}

// takenLately is takenDisks for lists that the pages read again and again: each
// question starts a helper process (BUG-875). Before something is done to a
// disk, ask takenDisks.
func (s *Server) takenLately(r *http.Request) map[string]bool {
	s.mu.Lock()
	copies, age := s.copies, s.now().Sub(s.copiesAt)
	s.mu.Unlock()
	if copies == nil || age < 0 || age >= copiesFresh {
		return s.takenDisks(r)
	}
	out := s.takenByPools()
	for _, d := range copies {
		out[d] = true
	}
	return out
}

// takenByPools: filesystems of the pools and of the media archives.
func (s *Server) takenByPools() map[string]bool {
	out := storage.PoolUUIDs(storage.DefaultPaths)
	for _, a := range s.knownArchives() {
		for _, d := range a.Disks {
			out[d.UUID] = true
		}
	}
	return out
}

// candidates: whole disks that hold no part of the OS, nothing mounted and
// no member of a pool (a btrfs pool is mounted through one of its disks:
// the others show its filesystem, unmounted) or a backup.
func candidates(rep system.DiskReport, taken map[string]bool) []StorageCandidate {
	return freeDrives(rep, taken, false)
}

// freeDrives with removable ones too, for backups.
func freeDrives(rep system.DiskReport, taken map[string]bool, removable bool) []StorageCandidate {
	out := []StorageCandidate{}
	for _, d := range rep.Drives {
		if d.System || d.Removable && !removable || len(d.Devices) == 0 || d.Size < storage.MinDiskSize {
			continue
		}
		if d.Erase != nil && d.Erase.State == tasks.Running {
			continue // zeros are written over it
		}
		busy := slices.ContainsFunc(d.Blocks, func(b system.Block) bool {
			return len(b.MountPoints) > 0 || b.Usage == "raid" || b.UUID != "" && taken[b.UUID]
		})
		if busy {
			continue
		}
		c := StorageCandidate{ID: d.ID, Device: d.Devices[0], Model: d.Model, Size: d.Size, Health: d.Health,
			HasData: slices.ContainsFunc(d.Blocks, func(b system.Block) bool {
				// The disk itself is among its blocks: alone and blank, it holds nothing.
				return b.Device != d.Devices[0] || b.FSType != "" || b.Usage != ""
			})}
		for _, b := range d.Blocks {
			if b.Label != "" {
				c.Labels = append(c.Labels, b.Label)
				c.Copies = c.Copies || b.Label == storage.CopiesLabel
			}
		}
		out = append(out, c)
	}
	return out
}

// storageInfo is GET /api/v1/storage: goals, pools, candidate disks.
func (s *Server) storageInfo(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	rep, err := s.listDisks(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	pools, canEncrypt := s.poolsAndKeys(r.Context(), 20*time.Second)
	writeJSON(w, http.StatusOK, map[string]any{
		"goals":       append(slices.Clone(storage.Goals), GoalArchive),
		"pools":       pools,
		"can_encrypt": canEncrypt,
		"archives":    s.archiveStates(r.Context(), 20*time.Second),
		"disks":       candidates(rep, s.takenLately(r)),
	})
}

// PoolView is a pool with its health (DIST-017).
type PoolView struct {
	storage.Pool
	Health *storage.Health `json:"health,omitempty"`
}

// poolsWithHealth asks the storage helper how each pool is doing; without
// an answer the pools are listed without health.
func (s *Server) poolsWithHealth(ctx context.Context, wait time.Duration) []PoolView {
	pools, _ := s.poolsAndKeys(ctx, wait)
	return pools
}

// poolsAndKeys also tells whether this system can keep the keys of encrypted
// pools (DIST-063).
func (s *Server) poolsAndKeys(ctx context.Context, wait time.Duration) (_ []PoolView, canEncrypt bool) {
	pools := storage.List(storage.DefaultPaths)
	var health map[string]storage.Health
	if s.Storage != nil {
		ctx, cancel := context.WithTimeout(ctx, wait)
		defer cancel()
		if resp, err := s.Storage.Do(ctx, privhelper.Request{Op: privhelper.OpPoolStatus}); err == nil {
			health, canEncrypt = resp.Health, resp.CanEncrypt
		} else {
			s.log().Warn("pool status", "err", err)
		}
	}
	out := make([]PoolView, 0, len(pools))
	for _, p := range pools {
		v := PoolView{Pool: p}
		if h, ok := health[p.Name]; ok {
			v.Health = &h
		}
		out = append(out, v)
	}
	return out, canEncrypt
}

// MediaWork is the owner ("who") of the inhibitor that mediaWork adds.
const MediaWork = "alpha-media"

// ownWork is what of ours a restart would cut off.
func (s *Server) ownWork(ctx context.Context, user string) []system.Inhibitor {
	return append(s.mediaWork(ctx, user), s.poolWork(ctx)...)
}

// mediaWork: somebody is watching, or a stream is being recorded; "why" is the
// word of the media server for it. It takes no lock of logind, so it is asked
// (BUG-969). A scan and a copy for a phone begin again by themselves. Without
// an answer the question is asked anyway.
func (s *Server) mediaWork(ctx context.Context, user string) []system.Inhibitor {
	if s.Media == nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	var now struct {
		Sessions int    `json:"sessions"`
		Reason   string `json:"reason"`
	}
	if err := s.askMedia(ctx, user, "system/activity", &now); err != nil {
		s.log().Warn("activity of the media server", "err", err)
		return nil
	}
	if now.Sessions > 0 {
		now.Reason = "playback"
	}
	if now.Reason != "playback" && now.Reason != "recording" {
		return nil
	}
	return []system.Inhibitor{{What: "shutdown", Who: MediaWork, Why: now.Reason, Mode: "delay"}}
}

// PoolWork is the owner ("who") of the inhibitors that poolWork adds.
const PoolWork = "kinolune-storage"

// poolWork lists the pools whose disk is being filled or whose copies are
// compared, in the form of logind's inhibitors: "why" is "<pool>: <state>".
// It may take a day, and btrfs begins again after a restart (BUG-397).
// The question is asked anyway when the pools do not answer in time.
func (s *Server) poolWork(ctx context.Context) []system.Inhibitor {
	var out []system.Inhibitor
	for _, p := range s.poolsWithHealth(ctx, 5*time.Second) {
		if p.Health == nil {
			continue
		}
		working := p.Health.State == storage.HealthRebuilding || p.Health.State == storage.HealthChecking ||
			p.Health.State == storage.HealthChanging && p.Health.Change.Error == ""
		if working {
			out = append(out, system.Inhibitor{What: "shutdown", Who: PoolWork, Why: p.Label() + ": " + p.Health.State, Mode: "delay"})
		}
	}
	// Bringing files back goes on after a restart, but there is no protection
	// until it is over (DIST-023).
	for _, a := range s.archiveStates(ctx, 5*time.Second) {
		if a.State == archive.StateRestoring {
			out = append(out, system.Inhibitor{What: "shutdown", Who: PoolWork, Why: a.Label() + ": " + a.State, Mode: "delay"})
		}
	}
	return out
}

// replaceDisk is POST /api/v1/storage/pools/{name}/replace: the new disk
// (a candidate id) takes the place of the failed or missing one; the
// rebuild runs on, GET /api/v1/storage shows its progress.
func (s *Server) replaceDisk(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	name := r.PathValue("name")
	if err := storage.ValidName(name); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return
	}
	var req struct {
		Disk          string `json:"disk"`
		EraseCopies   bool   `json:"erase_copies"`
		AdminPassword string `json:"admin_password"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	disks, ok := s.chosen(w, r, []string{req.Disk})
	if !ok {
		return
	}
	if s.Storage == nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "storage is not available")
		return
	}
	resp, ok := s.doWith(w, r, sess, s.Storage, privhelper.Request{
		Op: privhelper.OpPoolReplace, ActorPassword: req.AdminPassword,
		Pool: name, Disks: []string{disks[0].Device}, EraseCopies: req.EraseCopies,
	})
	if !ok {
		return
	}
	h := resp.Health[name]
	writeJSON(w, http.StatusAccepted, map[string]any{"pool": name, "health": h})
}

type storageRequest struct {
	Name          string   `json:"name"`
	Goal          string   `json:"goal"`
	Disks         []string `json:"disks"` // candidate ids
	EraseCopies   bool     `json:"erase_copies"`
	Encrypt       bool     `json:"encrypt"`
	AdminPassword string   `json:"admin_password"`
}

// chosen maps candidate ids to the disks.
func (s *Server) chosen(w http.ResponseWriter, r *http.Request, ids []string) ([]StorageCandidate, bool) {
	rep, err := s.listDisks(r.Context())
	if err != nil {
		s.systemError(w, err)
		return nil, false
	}
	all := candidates(rep, s.takenDisks(r))
	var out []StorageCandidate
	for _, id := range ids {
		i := slices.IndexFunc(all, func(c StorageCandidate) bool { return c.ID == id })
		if i < 0 {
			writeError(w, http.StatusBadRequest, "bad_request", "disk "+id+" cannot be used for a pool")
			return nil, false
		}
		out = append(out, all[i])
	}
	return out, true
}

// storagePlan is POST /api/v1/storage/plan: what a goal gives on the disks.
func (s *Server) storagePlan(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	var req storageRequest
	if !readJSON(w, r, &req) {
		return
	}
	disks, ok := s.chosen(w, r, req.Disks)
	if !ok {
		return
	}
	if req.Goal == GoalArchive {
		out, err := archivePlan(disks)
		if err != nil {
			why := err.Error()
			if x := (*storage.RefusedError)(nil); errors.As(err, &x) {
				why = x.Code // the pages have words for it
			}
			writeError(w, http.StatusBadRequest, "bad_request", why)
			return
		}
		writeJSON(w, http.StatusOK, out)
		return
	}
	sizes := make([]uint64, len(disks))
	for i, d := range disks {
		sizes[i] = d.Size
	}
	plan, err := storage.Compute(req.Goal, sizes)
	if err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"plan": plan, "layout": plan.Layout.Describe()})
}

// createPool is POST /api/v1/storage/pools: wipes the disks and builds the
// pool (an administrator's password, checked by the helper).
func (s *Server) createPool(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req storageRequest
	if !readJSON(w, r, &req) {
		return
	}
	if err := storage.ValidName(req.Name); err != nil {
		writeError(w, http.StatusBadRequest, "bad_request", err.Error())
		return
	}
	disks, ok := s.chosen(w, r, req.Disks)
	if !ok {
		return
	}
	devices := make([]string, len(disks))
	for i, d := range disks {
		devices[i] = d.Device
	}
	if s.Storage == nil {
		writeError(w, http.StatusServiceUnavailable, "unavailable", "storage is not available")
		return
	}
	if req.Goal == GoalArchive {
		if req.Encrypt {
			writeError(w, http.StatusBadRequest, "bad_request", "encrypt")
			return
		}
		s.archiveDo(w, r, sess, privhelper.Request{Op: privhelper.OpArchiveCreate, ActorPassword: req.AdminPassword,
			Pool: req.Name, Disks: devices, EraseCopies: req.EraseCopies}, true, http.StatusCreated)
		return
	}
	// Building takes longer than the server's write timeout allows others.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(6 * time.Minute))
	resp, ok := s.doWith(w, r, sess, s.Storage, privhelper.Request{
		Op: privhelper.OpPoolCreate, ActorPassword: req.AdminPassword,
		Pool: req.Name, Goal: req.Goal, Disks: devices, EraseCopies: req.EraseCopies, Encrypt: req.Encrypt,
	})
	if !ok {
		return
	}
	out := map[string]any{"pool": req.Name, "plan": resp.Plan}
	if resp.RecoveryKey != "" {
		out["recovery_key"] = resp.RecoveryKey
	}
	writeJSON(w, http.StatusCreated, out)
}
