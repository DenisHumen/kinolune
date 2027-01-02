// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"net/http"
	"slices"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/disks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// describeDisks adds what people gave to the disks, and the last work with each
// (DIST-070).
func (s *Server) describeDisks(rep *system.DiskReport) {
	file := s.DiskSettings
	if file == "" {
		file = disks.File
	}
	set, err := disks.Load(file)
	if err != nil {
		s.log().Error("settings of the disks", "err", err)
	}
	var all []tasks.Task
	if s.Tasks != nil {
		all, _ = s.Tasks.List()
	}
	for i := range rep.Drives {
		d := &rep.Drives[i]
		ref := d.Names.Ref()
		if ref == "" && len(d.Devices) > 0 {
			ref = d.Devices[0]
		}
		s.rememberDisk(*d)
		if d.HasBay {
			d.Bay = set.Bays[d.Names.Port]
		}
		// One that somebody uses now waits for nothing.
		d.Spare = slices.Contains(set.Spares, ref) && !slices.ContainsFunc(d.Blocks, func(b system.Block) bool { return b.FSType != "" })
		last := func(kinds ...string) *tasks.Task {
			for _, t := range all { // newest first
				if slices.Contains(kinds, t.Kind) && t.Disk == ref {
					return &t
				}
			}
			return nil
		}
		d.Check, d.Erase = last("disk_check", "disk_check_full"), last("disk_erase")
	}
}

// listDisks are the disks with what describeDisks knows of them.
func (s *Server) listDisks(ctx context.Context) (system.DiskReport, error) {
	rep, err := s.Disks.List(ctx)
	if err == nil {
		s.describeDisks(&rep)
	}
	return rep, err
}

// driveOf finds the disk with this id; the name of a device may have gone over
// to another one since the page was opened.
func (s *Server) driveOf(w http.ResponseWriter, r *http.Request, id, device string) (string, bool) {
	rep, err := s.Disks.List(r.Context())
	if err != nil {
		s.systemError(w, err)
		return "", false
	}
	for _, d := range rep.Drives {
		if d.ID == id && len(d.Devices) > 0 && (device == "" || d.Devices[0] == "/dev/"+device) {
			return d.Devices[0], true
		}
	}
	writeError(w, http.StatusNotFound, "not_found", "no such disk")
	return "", false
}

// diskDo is everything that is done with one disk.
func (s *Server) diskDo(op string, full bool) func(http.ResponseWriter, *http.Request, *auth.Session) {
	return func(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
		var req struct {
			ID            string `json:"id"`
			Full          bool   `json:"full"`
			On            bool   `json:"on"`
			EraseCopies   bool   `json:"erase_copies"`
			AdminPassword string `json:"admin_password"`
		}
		if !readJSON(w, r, &req) {
			return
		}
		dev, ok := s.driveOf(w, r, req.ID, r.PathValue("device"))
		if !ok {
			return
		}
		ask := privhelper.Request{Op: op, Disks: []string{dev}, EraseCopies: req.EraseCopies, ActorPassword: req.AdminPassword}
		switch op {
		case privhelper.OpDiskCheck:
			ask.Full = req.Full
		case privhelper.OpDiskErase:
			ask.Full = full
		default:
			ask.Full = req.On
		}
		withPassword := op == privhelper.OpDiskErase || op == privhelper.OpDiskSpare && req.On
		if _, ok := s.ask(w, r, sess, s.Storage, ask, withPassword); !ok {
			return
		}
		if op == privhelper.OpDiskCheck || full {
			w.WriteHeader(http.StatusAccepted)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

// diskBays is PUT /api/v1/disks/bays.
func (s *Server) diskBays(w http.ResponseWriter, r *http.Request, sess *auth.Session) {
	var req struct {
		Bays map[string]int `json:"bays"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	bays := map[string]int{}
	for id, n := range req.Bays {
		dev, ok := s.driveOf(w, r, id, "")
		if !ok {
			return
		}
		bays[dev] = n
	}
	if _, ok := s.ask(w, r, sess, s.Storage, privhelper.Request{Op: privhelper.OpDiskBays, Bays: bays}, false); ok {
		w.WriteHeader(http.StatusNoContent)
	}
}
