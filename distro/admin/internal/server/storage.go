// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"net/http"
	"slices"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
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
}

// candidates: whole disks that hold no part of the OS, nothing mounted and
// no member of a pool (a btrfs pool is mounted through one of its disks:
// the others show its filesystem, unmounted).
func candidates(rep system.DiskReport, pools []storage.Pool) []StorageCandidate {
	return freeDrives(rep, pools, false)
}

// freeDrives with removable ones too, for backups.
func freeDrives(rep system.DiskReport, pools []storage.Pool, removable bool) []StorageCandidate {
	inPool := map[string]bool{}
	for _, p := range pools {
		if p.UUID != "" {
			inPool[p.UUID] = true
		}
	}
	var out []StorageCandidate
	for _, d := range rep.Drives {
		if d.System || d.Removable && !removable || len(d.Devices) == 0 || d.Size < storage.MinDiskSize {
			continue
		}
		busy := slices.ContainsFunc(d.Blocks, func(b system.Block) bool {
			return len(b.MountPoints) > 0 || b.Usage == "raid" || inPool[b.UUID]
		})
		if busy {
			continue
		}
		out = append(out, StorageCandidate{ID: d.ID, Device: d.Devices[0], Model: d.Model, Size: d.Size,
			Health: d.Health, HasData: len(d.Blocks) > 0})
	}
	return out
}

// storageInfo is GET /api/v1/storage: goals, pools, candidate disks.
func (s *Server) storageInfo(w http.ResponseWriter, r *http.Request, _ *auth.Session) {
	rep, err := s.Disks.List(r.Context())
	if err != nil {
		s.systemError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"goals": storage.Goals,
		"pools": s.poolsWithHealth(r),
		"disks": candidates(rep, storage.List(storage.DefaultPaths)),
	})
}

// PoolView is a pool with its health (DIST-017).
type PoolView struct {
	storage.Pool
	Health *storage.Health `json:"health,omitempty"`
}

// poolsWithHealth asks the storage helper how each pool is doing; without
// an answer the pools are listed without health.
func (s *Server) poolsWithHealth(r *http.Request) []PoolView {
	pools := storage.List(storage.DefaultPaths)
	var health map[string]storage.Health
	if s.Storage != nil && len(pools) > 0 {
		ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
		defer cancel()
		if resp, err := s.Storage.Do(ctx, privhelper.Request{Op: privhelper.OpPoolStatus}); err == nil {
			health = resp.Health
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
		Pool: name, Disks: []string{disks[0].Device},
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
	AdminPassword string   `json:"admin_password"`
}

// chosen maps candidate ids to the disks.
func (s *Server) chosen(w http.ResponseWriter, r *http.Request, ids []string) ([]StorageCandidate, bool) {
	rep, err := s.Disks.List(r.Context())
	if err != nil {
		s.systemError(w, err)
		return nil, false
	}
	all := candidates(rep, storage.List(storage.DefaultPaths))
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
	// Building takes longer than the server's write timeout allows others.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(6 * time.Minute))
	resp, ok := s.doWith(w, r, sess, s.Storage, privhelper.Request{
		Op: privhelper.OpPoolCreate, ActorPassword: req.AdminPassword,
		Pool: req.Name, Goal: req.Goal, Disks: devices,
	})
	if !ok {
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"pool": req.Name, "plan": resp.Plan})
}
