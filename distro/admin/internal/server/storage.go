// SPDX-License-Identifier: MPL-2.0

package server

import (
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

// candidates: whole disks that hold no part of the OS and nothing mounted.
func candidates(rep system.DiskReport) []StorageCandidate {
	var out []StorageCandidate
	for _, d := range rep.Drives {
		if d.System || d.Removable || len(d.Devices) == 0 || d.Size < storage.MinDiskSize {
			continue
		}
		busy := slices.ContainsFunc(d.Blocks, func(b system.Block) bool { return len(b.MountPoints) > 0 || b.Usage == "raid" })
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
		"pools": storage.List(storage.DefaultPaths),
		"disks": candidates(rep),
	})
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
	all := candidates(rep)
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
