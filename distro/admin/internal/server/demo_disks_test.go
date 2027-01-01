// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/disks"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/samba"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// What is done with one disk of the demo (DIST-070) and the work that goes on
// by itself: checks, erasing, the move of a folder (DIST-072). Hours are a
// minute here.

const (
	demoCloseAt = 24 * time.Second // of demoMoveTime: the folder is read-only
	demoCarryAt = 30 * time.Second // it is in its place, the versions come after
	demoShort   = 20 * time.Second
	demoLong    = 90 * time.Second
)

// demoMoved is how far the files are, and after them the versions.
func demoMoved(age time.Duration, f samba.Folder) float64 {
	part := age.Seconds() / demoCloseAt.Seconds()
	if f.Carry != nil {
		part = (age - demoCarryAt).Seconds() / (demoMoveTime - demoCarryAt).Seconds()
	}
	return max(0, min(part, 0.99))
}

func demoName(dev string) disks.Names {
	dev = filepath.Base(dev)
	return disks.Names{Port: "by-path/demo-" + dev, ID: "by-id/demo-" + dev}
}

// demoNames gives the disks a bay each; a stick has none.
type demoNames struct{ Disks }

func (d demoNames) List(ctx context.Context) (system.DiskReport, error) {
	rep, err := d.Disks.List(ctx)
	for i := range rep.Drives {
		x := &rep.Drives[i]
		if len(x.Devices) == 0 {
			continue
		}
		x.Names = demoName(x.Devices[0])
		if x.Bus == "usb" {
			x.Names.Port = ""
		}
		x.HasBay = x.Names.Port != ""
		if demoState.isClean(x.Devices[0]) && len(x.Blocks) > 1 {
			x.Blocks = x.Blocks[:1]
		}
	}
	return rep, err
}

// demoDiskWork plays the disk actions of the helper.
type demoDiskWork struct {
	Accounts
	file    string
	disks   Disks
	history *tasks.Store
}

func (d *demoDiskWork) settings(change func(*disks.Settings)) error {
	s, err := disks.Load(d.file)
	if err != nil {
		return err
	}
	change(&s)
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	return samba.WriteAtomic(d.file, b, 0o600)
}

// work runs in the history until its time is over or a person stops it.
func (d *demoDiskWork) work(key string, t tasks.Task, long time.Duration, end func(stopped bool) error) {
	began := time.Now()
	t.CanStop = true
	go func() {
		_ = d.history.Run(context.Background(), key, t, func(context.Context) float64 { return min(time.Since(began).Seconds()/long.Seconds(), 1) },
			func(ctx context.Context) error {
				select {
				case <-ctx.Done():
					return errors.Join(ctx.Err(), end(true))
				case <-time.After(long):
					return end(false)
				}
			})
	}()
}

// title is what a person finds printed on the disk.
func (d *demoDiskWork) title(dev string) string {
	rep, _ := d.disks.List(context.Background())
	for _, x := range rep.Drives {
		if slices.Contains(x.Devices, dev) {
			return x.Model + " …" + x.Serial[max(0, len(x.Serial)-4):]
		}
	}
	return filepath.Base(dev)
}

func (d *demoDiskWork) busy(ref string) bool {
	all, _ := d.history.List()
	return slices.ContainsFunc(all, func(t tasks.Task) bool { return t.Disk == ref && t.State == tasks.Running })
}

func (d *demoDiskWork) Do(ctx context.Context, req privhelper.Request) (r privhelper.Response, err error) {
	r.OK = true
	password := func() error {
		if a, ok := accounts[req.Actor]; !ok || a.pass != req.ActorPassword {
			return fmt.Errorf("%w: wrong administrator password", privhelper.ErrDenied)
		}
		return nil
	}
	switch req.Op {
	case privhelper.OpDiskBays:
		used := map[int]bool{}
		for _, n := range req.Bays {
			if n < 0 || n > disks.MaxBay || n > 0 && used[n] {
				return r, fmt.Errorf("%w: bay", privhelper.ErrBadRequest)
			}
			used[n] = true
		}
		return r, d.settings(func(s *disks.Settings) {
			for dev := range req.Bays {
				s.SetBay(demoName(dev).Port, 0)
			}
			for dev, n := range req.Bays {
				if n > 0 {
					s.SetBay(demoName(dev).Port, n)
				}
			}
		})
	case privhelper.OpDiskBlink:
		return r, nil
	case privhelper.OpDiskCheck, privhelper.OpDiskSpare, privhelper.OpDiskErase:
	default:
		return d.Accounts.Do(ctx, req)
	}
	dev := req.Disks[0]
	ref := demoName(dev).Ref()
	t := tasks.Task{Kind: req.Op, Object: d.title(dev), Disk: ref}
	if req.Op == privhelper.OpDiskSpare && !req.Full {
		return r, d.settings(func(s *disks.Settings) { s.SetSpare(ref, false) })
	}
	if req.Op != privhelper.OpDiskCheck {
		if err := password(); err != nil {
			return r, err
		}
		if !demoState.isFree(dev) {
			return r, demoRefuse(dev + " is in use")
		}
	}
	if d.busy(ref) {
		return r, demoRefuse("busy")
	}
	switch {
	case req.Op == privhelper.OpDiskCheck && dev == "/dev/sdb":
		return r, demoRefuse("no_check")
	case req.Op == privhelper.OpDiskCheck:
		long := demoShort
		if req.Full {
			long = demoLong
		}
		d.work("disk/"+filepath.Base(dev), t, long, func(bool) error { return nil })
		return r, nil
	}
	if demoState.clean(dev, req.EraseCopies) {
		return r, demoRefuse(dev + " holds backup copies of Kinolune")
	}
	spare := req.Op == privhelper.OpDiskSpare
	if !spare && req.Full {
		d.work("disk/"+filepath.Base(dev), t, demoLong, func(bool) error { return nil })
	}
	return r, d.settings(func(s *disks.Settings) { s.SetSpare(ref, spare) })
}

// demoMoves gives the move of a folder its line in the history.
type demoMoves struct {
	Accounts
	work    *demoDiskWork
	folders *demoFolders
}

func (d *demoMoves) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	r, err := d.Accounts.Do(ctx, req)
	if err != nil || req.Op != privhelper.OpFolderMove || r.Settings == nil {
		return r, err
	}
	i := slices.IndexFunc(r.Settings.Folders, func(f samba.Folder) bool { return f.ID == req.Folder.ID })
	d.work.work("move-folder/"+req.Folder.ID, tasks.Task{Kind: "folder_move", Object: r.Settings.Folders[i].Name}, demoMoveTime, func(stopped bool) error {
		if stopped {
			d.folders.stay(req.Folder.ID)
		}
		return nil
	})
	return r, nil
}

// clean wipes a disk; true: it has copies and nobody said that they may go.
func (d *demoPools) clean(dev string, copies bool) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	if dev == "/dev/sdl" && !copies && !d.wiped[dev] {
		return true
	}
	if d.wiped == nil {
		d.wiped = map[string]bool{}
	}
	d.wiped[dev] = true
	return false
}

func (d *demoPools) isClean(dev string) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.wiped[dev]
}

// stay: a move that a person has stopped.
func (d *demoFolders) stay(id string) {
	d.f.mu.Lock()
	defer d.f.mu.Unlock()
	delete(d.moved, id)
	list := slices.Clone(d.f.settings.Folders)
	for i := range list {
		if list[i].ID == id {
			list[i] = list[i].Settled()
		}
	}
	d.f.settings.Folders = list
}

// demoDisks is called by demoRich after demoPeople, which makes the history.
func demoDisks(t *testing.T, e *env, folders *demoFolders) {
	t.Helper()
	dir := t.TempDir()
	e.srv.DiskSettings = filepath.Join(dir, "disks.json")
	w := &demoDiskWork{Accounts: e.srv.Storage, disks: e.srv.Disks, file: e.srv.DiskSettings, history: e.srv.Tasks}
	e.srv.Storage, e.srv.Disks = &demoMoves{Accounts: w, work: w, folders: folders}, demoNames{e.srv.Disks}
	if err := w.settings(func(s *disks.Settings) { s.SetBay(demoName("sde").Port, 3); s.SetBay(demoName("sdf").Port, 4) }); err != nil {
		t.Fatal(err)
	}
	for _, x := range []struct {
		dev, state, why string
		days            int
	}{{"sde", tasks.OK, "", 12}, {"sdf", tasks.Stopped, "", 3}, {"sda", tasks.Failed, disks.ErrBad.Error() + ": read failure", 1}, {"sdg", tasks.Failed, "smartctl: no answer", 2}} {
		old := *e.srv.Tasks
		old.Now = func() time.Time { return time.Now().AddDate(0, 0, -x.days) }
		a, err := old.Begin(tasks.Task{Kind: "disk_check", Object: w.title("/dev/" + x.dev), Disk: demoName(x.dev).Ref(), CanStop: true})
		if err != nil {
			t.Fatal(err)
		}
		_ = a.End(x.state, x.why)
	}
}
