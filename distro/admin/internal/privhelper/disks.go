// SPDX-License-Identifier: MPL-2.0

package privhelper

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/disks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/snapshots"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// Operations on one disk, Disks[0] (DIST-070).
const (
	// OpDiskCheck starts the check the disk does itself; Full: all of it.
	OpDiskCheck = "disk_check"
	// OpDiskBlink blinks the lamp for a minute, or stops it (Full false).
	OpDiskBlink = "disk_blink"
	// OpDiskBays gives the sockets of disks their numbers (Bays).
	OpDiskBays = "disk_bays"
	// OpDiskSpare: the disk takes the place of a broken one by itself; its
	// files go then. Full false takes that back.
	OpDiskSpare = "disk_spare"
	// OpDiskErase makes a free disk empty; Full: zeros on all of it.
	OpDiskErase = "disk_erase"
)

var diskOps = []string{OpDiskCheck, OpDiskBlink, OpDiskBays, OpDiskSpare, OpDiskErase}

// Jobs with a disk.
const (
	JobDiskCheck = "check-disk"
	JobDiskRead  = "check-disk-full"
	JobDiskBlink = "blink-disk"
	JobDiskErase = "erase-disk"
)

const blinkUnit = "kinolune-blink.service"

var wholeDiskRE = regexp.MustCompile(`^/dev/[a-z0-9]{1,32}$`)

func (h *Helper) diskDir() string {
	if h.Paths.DiskLinks != "" {
		return h.Paths.DiskLinks
	}
	return disks.Dir
}

// diskRef names a disk for a job: sdb may be another one when it begins.
func (h *Helper) diskRef(dev string) string {
	if r := disks.Look(h.diskDir(), dev).Ref(); r != "" {
		return r
	}
	return dev
}

func (h *Helper) diskOf(ref string) (string, error) {
	if wholeDiskRE.MatchString(ref) {
		return ref, nil
	}
	if kind, name, ok := strings.Cut(ref, "/"); !ok || (kind != "by-id" && kind != "by-path") || strings.Contains(name, "/") || name == ".." {
		return "", errors.New("no name of a disk")
	}
	return filepath.EvalSymlinks(filepath.Join(h.diskDir(), ref))
}

// diskTitle is what a person finds printed on the disk.
func (h *Helper) diskTitle(ctx context.Context, dev string) string {
	out, err := h.Run.Run(ctx, "", "lsblk", "-J", "-d", "-o", "MODEL,SERIAL,TYPE", dev)
	var r struct {
		Devices []struct{ Model, Serial, Type string } `json:"blockdevices"`
	}
	if err != nil || json.Unmarshal([]byte(out), &r) != nil || len(r.Devices) != 1 {
		return filepath.Base(dev)
	}
	d := r.Devices[0]
	name := strings.TrimSpace(d.Model)
	if s := strings.TrimSpace(d.Serial); s != "" {
		name += " …" + s[max(0, len(s)-4):]
	}
	if name == "" {
		return filepath.Base(dev)
	}
	return name
}

func (h *Helper) diskOp(ctx context.Context, req Request) (resp Response, err error) {
	if req.Op == OpDiskBays {
		return resp, h.setBays(req.Bays)
	}
	if req.Op == OpDiskBlink && !req.Full {
		_, err := h.Run.Run(ctx, "", "systemctl", "stop", blinkUnit)
		return resp, err
	}
	if len(req.Disks) != 1 {
		return resp, fail(CodeBadRequest, "one disk expected")
	}
	dev, err := filepath.EvalSymlinks(req.Disks[0])
	if err != nil || !strings.HasPrefix(req.Disks[0], "/dev/") || !h.wholeDisk(ctx, dev) {
		return resp, fail(CodeNotFound, "no such disk")
	}
	ref, unit := h.diskRef(dev), "kinolune-disk-"+filepath.Base(dev)+".service"
	switch req.Op {
	case OpDiskBlink:
		// One lamp at a time, or nobody knows which is meant.
		_, _ = h.Run.Run(ctx, "", "systemctl", "stop", blinkUnit)
		return resp, h.background(ctx, blinkUnit, "Kinolune OS: the lamp of a disk", JobDiskBlink, ref)
	case OpDiskCheck:
		c, err := disks.Ask(ctx, h.Run, dev)
		switch {
		case err != nil || !c.Can:
			return resp, fail(CodeConflict, "no_check")
		case h.diskBusy(ctx, unit):
			return resp, fail(CodeConflict, "busy")
		}
		job := JobDiskCheck
		if req.Full {
			job = JobDiskRead
		}
		return resp, h.background(ctx, unit, "Kinolune OS: a check of a disk", job, ref)
	case OpDiskSpare:
		if !req.Full {
			return resp, h.diskSettings(func(s *disks.Settings) error { s.SetSpare(ref, false); return nil })
		}
	}
	if err := h.verifyAdmin(req); err != nil {
		return resp, err
	}
	if h.diskBusy(ctx, unit) {
		return resp, fail(CodeConflict, "busy")
	}
	err = h.storageLocked(func() error {
		if _, err := h.freeDisks(ctx, req); err != nil {
			return err
		}
		if req.Op == OpDiskSpare {
			if ref == dev {
				return fail(CodeConflict, "no_name") // after a start it could be another disk
			}
			h.log().Info("a spare disk", "disk", ref, "actor", req.Actor)
			// Empty from now on: a disk with anything on it is never taken by itself.
			if err := h.wipe(ctx, dev); err != nil {
				return fail(CodeFailed, "%v", err)
			}
			return h.diskSettings(func(s *disks.Settings) error { s.SetSpare(ref, true); return nil })
		}
		h.log().Info("erasing a disk", "disk", ref, "whole", req.Full, "actor", req.Actor)
		if err := h.diskSettings(func(s *disks.Settings) error { s.SetSpare(ref, false); return nil }); err != nil {
			return err
		}
		if err := h.wipe(ctx, dev); err != nil {
			return fail(CodeFailed, "%v", err)
		}
		if req.Full {
			return h.background(ctx, unit, "Kinolune OS: erasing a disk", JobDiskErase, ref)
		}
		return nil
	})
	return resp, err
}

func (h *Helper) wholeDisk(ctx context.Context, dev string) bool {
	out, err := h.Run.Run(ctx, "", "lsblk", "-d", "-n", "-o", "TYPE", dev)
	return err == nil && strings.TrimSpace(out) == "disk"
}

func (h *Helper) diskBusy(ctx context.Context, unit string) bool {
	out, _ := h.Run.Run(ctx, "", "systemctl", "is-active", unit)
	return strings.TrimSpace(out) == "active"
}

// wipe takes what was on the partitions first: made anew in the same places,
// they would show it again.
func (h *Helper) wipe(ctx context.Context, dev string) error {
	out, err := h.Run.Run(ctx, "", "lsblk", "-n", "-l", "-p", "-o", "PATH,TYPE", dev)
	if err != nil {
		return err
	}
	for l := range strings.Lines(out) {
		if f := strings.Fields(l); len(f) == 2 && f[1] == "part" {
			if _, err := h.Run.Run(ctx, "", "wipefs", "-a", f[0]); err != nil {
				return err
			}
		}
	}
	if _, err := h.Run.Run(ctx, "", "wipefs", "-a", dev); err != nil {
		return err
	}
	_, _ = h.Run.Run(ctx, "", "blockdev", "--rereadpt", dev)
	return nil
}

func (h *Helper) diskSettings(f func(*disks.Settings) error) error {
	return h.locked(func() error {
		s, err := disks.Load(h.Paths.Disks)
		if err != nil {
			return err
		}
		if err := f(&s); err != nil {
			return err
		}
		b, err := json.Marshal(s)
		if err != nil {
			return err
		}
		return samba.WriteAtomic(h.Paths.Disks, b, 0o644)
	})
}

func (h *Helper) setBays(bays map[string]int) error {
	if len(bays) == 0 || len(bays) > 4*disks.MaxBay {
		return fail(CodeBadRequest, "bays missing")
	}
	used := map[int]bool{}
	for _, n := range bays {
		if n < 0 || n > disks.MaxBay || n > 0 && used[n] {
			return fail(CodeBadRequest, "bay")
		}
		used[n] = true
	}
	ports := map[string]int{}
	for dev, n := range bays {
		p := disks.Look(h.diskDir(), dev).Port
		if p == "" {
			return fail(CodeConflict, "no_port")
		}
		ports[p] = n
	}
	return h.diskSettings(func(s *disks.Settings) error {
		for p := range ports {
			s.SetBay(p, 0)
		}
		for p, n := range ports {
			if n > 0 {
				s.SetBay(p, n)
			}
		}
		return nil
	})
}

// DiskJob does a job with the disk ref.
func (h *Helper) DiskJob(ctx context.Context, job, ref string) error {
	dev, err := h.diskOf(ref)
	if err != nil {
		return err
	}
	if job == JobDiskBlink {
		ctx, cancel := context.WithTimeout(ctx, disks.BlinkFor)
		defer cancel()
		return disks.Blink(ctx, "/sys", dev)
	}
	title := h.diskTitle(ctx, dev)
	t := tasks.Task{Kind: "disk_check", Object: title, Disk: ref, CanStop: true}
	switch job {
	case JobDiskErase:
		t.Kind = "disk_erase"
	case JobDiskRead:
		t.Kind = "disk_check_full"
	}
	done := make(chan float64, 1)
	say := func(p float64) {
		select {
		case <-done:
		default:
		}
		done <- p
	}
	last := -1.0
	progress := func(context.Context) float64 {
		select {
		case last = <-done:
		default:
		}
		return last
	}
	return h.history().Run(ctx, "disk/"+filepath.Base(dev), t, progress, func(ctx context.Context) error {
		if job == JobDiskErase {
			return disks.Zero(ctx, dev, say)
		}
		every := 30 * time.Second
		if job == JobDiskCheck {
			every = 5 * time.Second
		}
		err := disks.RunCheck(ctx, h.Run, dev, job == JobDiskRead, every, say)
		n, key := h.diskNotices(ctx), "disk-check:"+ref
		if errors.Is(err, disks.ErrBad) {
			n.Raise(notify.Notice{Key: key, Code: notify.CodeDiskCheck, Level: notify.Critical, Params: map[string]string{"disk": title}})
		} else if err == nil {
			n.Resolve(key)
		}
		return err
	})
}

// --- repairing by itself ---------------------------------------------------------------------

// spareWait: a disk that is only late, or whose cable was touched, comes back.
const spareWait = 10 * time.Minute

// Repair puts a waiting disk in the place of one that is gone. It is asked
// every five minutes, with the health of the pools.
func (h *Helper) Repair(ctx context.Context) error {
	s, err := disks.Load(h.Paths.Disks)
	if err != nil || len(s.Spares) == 0 {
		return err
	}
	return h.storageLocked(func() error {
		var errs []error
		for _, p := range storage.List(h.Storage) {
			st := storage.Physical(storage.Status(ctx, h.Run, h.Storage, p.Name, nil))
			mark := filepath.Join(h.Storage.Work, "broken-"+p.Name)
			lost := slices.ContainsFunc(st.Members, func(m storage.Member) bool {
				return m.State == storage.MemberFailed || m.State == storage.MemberMissing
			})
			if st.State != storage.HealthDegraded || st.OneCopy || !lost {
				_ = os.Remove(mark)
				continue
			}
			fi, err := os.Stat(mark)
			if err != nil {
				errs = append(errs, os.WriteFile(mark, nil, 0o600))
				continue
			}
			if h.now().Sub(fi.ModTime()) < spareWait {
				continue
			}
			used, err := h.useSpare(ctx, p, st)
			errs = append(errs, err)
			if used {
				_ = os.Remove(mark)
				return errors.Join(errs...) // the rest in five minutes
			}
		}
		return errors.Join(errs...)
	})
}

func (h *Helper) useSpare(ctx context.Context, p storage.Pool, st storage.Health) (bool, error) {
	// As big as the smallest that is left: those were enough for the pool.
	need := uint64(0)
	for _, m := range st.Members {
		if m.Device == "" || m.State == storage.MemberMissing {
			continue
		}
		if n := h.diskSize(ctx, m.Device); n > 0 && (need == 0 || n < need) {
			need = n
		}
	}
	s, err := disks.Load(h.Paths.Disks)
	if err != nil || need == 0 {
		return false, err
	}
	var best storage.Disk
	name := ""
	for _, ref := range s.Spares {
		dev, err := h.diskOf(ref)
		if err != nil {
			continue // not here now
		}
		free, err := h.freeDisks(ctx, Request{Disks: []string{dev}})
		if err == nil && !h.empty(ctx, dev) {
			err = errors.New("somebody has put something on it")
		}
		if err != nil {
			h.log().Warn("the spare disk is in use", "disk", ref, "err", err)
			continue
		}
		if d := free[0]; d.Size >= need && (name == "" || d.Size < best.Size) {
			best, name = d, ref
		}
	}
	if name == "" {
		return false, nil
	}
	title := h.diskTitle(ctx, best.Path)
	h.log().Info("a spare disk takes the place of a broken one", "pool", p.Name, "disk", name)
	a, _ := h.history().Begin(tasks.Task{Kind: "pool_replace", Object: p.Label()})
	// Only once, whatever comes of it: the next try is for a person.
	if err := h.diskSettings(func(s *disks.Settings) error { s.SetSpare(name, false); return nil }); err != nil {
		return false, err
	}
	c := &storage.Creator{Run: h.Run, Paths: h.Storage}
	err = c.Replace(ctx, p.Name, best)
	n := notify.Notice{Key: "spare:" + p.Name, Code: notify.CodeSpareUsed, Level: notify.Warning, Params: map[string]string{"pool": p.Label(), "disk": title}}
	state, why := tasks.OK, ""
	if err != nil {
		n.Code, n.Level = notify.CodeSpareFailed, notify.Critical
		state, why = tasks.Failed, err.Error()
	}
	h.diskNotices(ctx).Raise(n)
	if a != nil {
		_ = a.End(state, why)
	}
	return true, err
}

func (h *Helper) empty(ctx context.Context, dev string) bool {
	out, err := h.Run.Run(ctx, "", "lsblk", "-n", "-l", "-o", "TYPE,FSTYPE,PTTYPE", dev)
	return err == nil && strings.TrimSpace(out) == "disk"
}

func (h *Helper) diskSize(ctx context.Context, dev string) uint64 {
	out, err := h.Run.Run(ctx, "", "lsblk", "-J", "-b", "-d", "-o", "SIZE", dev)
	var r struct {
		Devices []struct{ Size uint64 } `json:"blockdevices"`
	}
	if err != nil || json.Unmarshal([]byte(out), &r) != nil || len(r.Devices) != 1 {
		return 0
	}
	return r.Devices[0].Size
}

func (h *Helper) diskNotices(ctx context.Context) snapshots.Notices {
	if h.DiskNotices != nil {
		return *h.DiskNotices
	}
	return notices(ctx, h.log())
}
