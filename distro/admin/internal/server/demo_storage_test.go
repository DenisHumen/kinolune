// SPDX-License-Identifier: MPL-2.0

package server

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/storage"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// demoPools plays the storage helper of the demo with state (DIST-064): a pool
// can be made, changed, connected and erased there, and its work goes on for a
// minute. Made by demoRich only: tests and fixtures do not have it.
type demoPools struct {
	mu     sync.Mutex
	health map[string]storage.Health
	goal   map[string]string
	began  map[string]time.Time
	size   map[string]uint64 // of a disk by its device
	free   []string          // devices a pool may take
	found  []storage.Found
	wiped  map[string]bool // by a disk action
}

var demoState *demoPools

const (
	demoWork = time.Minute
	demoKey  = "KINO-LUNE-DEMO-ONLY-NOTA-REAL-KEYS-LAST"
)

func newDemoPools() *demoPools {
	m := func(dev string, id int, state string) storage.Member {
		return storage.Member{Device: dev, Devid: id, State: state}
	}
	d := &demoPools{
		health: map[string]storage.Health{
			"media": {State: storage.HealthDegraded, Rebuild: -1, Members: []storage.Member{m("/dev/sdb1", 1, storage.MemberOK), m("", 2, storage.MemberMissing)}},
			"safe":  {State: storage.HealthOK, Rebuild: -1, Members: []storage.Member{m("/dev/sde1", 1, storage.MemberOK), m("/dev/sdf1", 2, storage.MemberOK)}},
		},
		goal: map[string]string{"media": storage.GoalMirror, "safe": storage.GoalMirror}, began: map[string]time.Time{},
		size: map[string]uint64{"/dev/sdb": 4e12, "/dev/sde": 8e12, "/dev/sdf": 8e12, "/dev/sdg": 1e12, "/dev/sdh": 12e12, "/dev/sdi": 8e12, "/dev/sdj": 2e12, "/dev/sdk": 2e12, "/dev/sdl": 4e12},
		free: []string{"/dev/sdg"},
	}
	if !demoPlain() {
		d.free = append(d.free, "/dev/sdh", "/dev/sdi", "/dev/sdl")
		old := func(dev, serial string, tb uint64) storage.OldDisk {
			return storage.OldDisk{Device: dev, Model: "Toshiba N300", Serial: serial, Size: tb * 1e12}
		}
		d.found = []storage.Found{
			{UUID: "f0f0f0f0f0f0", Name: "vault", Disks: []storage.OldDisk{old("/dev/sdj", "81G0A3K1", 2), old("/dev/sdk", "81G0A3K2", 2)}, Encrypted: true, Locked: true, NeedsKey: true},
			{UUID: "demo-office", Name: "office", Disks: []storage.OldDisk{old("/dev/sdt", "81G0A3K7", 4)}},
			{UUID: "demo-broken", Name: "attic", Disks: []storage.OldDisk{old("/dev/sdu", "81G0A3K9", 4)}, Problem: storage.ProblemMissing},
		}
	}
	return d
}

// drives: three more disks that a pool may take: an empty one, one with files, one with copies.
func (d *demoPools) drives(add func(dev, model, serial string, size uint64, blocks ...system.Block)) {
	if d == nil || demoPlain() {
		return
	}
	add("sdh", "Seagate Exos X12", "ZCH0XXT8", 12e12)
	add("sdi", "WD Red Pro", "V8GXXX5N", 8e12, system.Block{Device: "/dev/sdi1", Size: 8e12 - 1e9, FSType: "ext4", Usage: "filesystem", Label: "photos"})
	add("sdl", "WD Elements", "WXL2A118", 4e12, system.Block{Device: "/dev/sdl1", Size: 4e12 - 1e9, FSType: "ext4", Usage: "filesystem", Label: storage.CopiesLabel})
}

func (d *demoPools) isFree(dev string) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return slices.Contains(d.free, dev)
}

func demoUnit(pool string) string {
	return filepath.Join(storage.DefaultPaths.Units, "var-srv-pools-"+pool+".mount")
}

func (d *demoPools) writeUnit(pool, title, layout string, crypt bool) error {
	head := "[Unit]\n"
	if title != "" {
		head += "X-KinoluneTitle=" + title + "\n"
	}
	if crypt {
		head += "X-KinoluneCrypt=" + demoCrypt + "\n"
	}
	return os.WriteFile(demoUnit(pool), []byte(head+"Description=Storage pool "+pool+" ("+layout+")\n[Mount]\nWhat=/dev/disk/by-uuid/demo-"+pool+"\nWhere=/var/srv/pools/"+pool+"\n"), 0o644)
}

func (d *demoPools) pool(name string) (storage.Pool, bool) {
	all := storage.List(storage.DefaultPaths)
	i := slices.IndexFunc(all, func(p storage.Pool) bool { return p.Name == name })
	if i < 0 {
		return storage.Pool{}, false
	}
	return all[i], true
}

func demoRefuse(code string) error { return fmt.Errorf("%w: %s", privhelper.ErrConflict, code) }

func (d *demoPools) sizes(ms []storage.Member) (out []uint64) {
	for _, m := range ms {
		dev := strings.TrimRight(m.Device, "0123456789")
		if d.size[dev] == 0 {
			d.size[dev] = 4e12
		}
		out = append(out, d.size[dev])
	}
	return out
}

func (d *demoPools) take(devs []string) {
	d.free = slices.DeleteFunc(d.free, func(x string) bool { return slices.Contains(devs, x) })
}

func (d *demoPools) plan(req privhelper.Request) (p storage.ChangePlan, members []storage.Member, err error) {
	h := d.health[req.Pool]
	goal := req.Goal
	if goal == "" {
		goal = d.goal[req.Pool]
	}
	now, _ := storage.Compute(d.goal[req.Pool], d.sizes(h.Members))
	shape := func(x storage.Plan, n int) storage.Shape {
		return storage.Shape{Goal: x.Goal, Layout: x.Layout.Describe(), Capacity: x.Capacity, Tolerates: x.Tolerates, Disks: n, Unused: x.Unused}
	}
	last := 0
	for _, m := range h.Members {
		last = max(last, m.Devid)
		if !slices.Contains(req.Devids, m.Devid) {
			members = append(members, m)
		}
	}
	for i, dev := range req.Disks {
		members = append(members, storage.Member{Device: dev, Devid: last + 1 + i, State: storage.MemberOK})
	}
	s := demoPoolSizes[req.Pool]
	p.Now, p.Used, p.Need = shape(now, len(h.Members)), s[0]-s[1], s[0]-s[1]
	p.Now.Capacity = s[0]
	then, err := storage.Compute(goal, d.sizes(members))
	p.Then = shape(then, len(members))
	p.Seconds = max(p.Used/120e6, 600)
	switch {
	case h.State == storage.HealthDegraded:
		p.Refuse = "degraded"
	case h.State != storage.HealthOK:
		p.Refuse = "busy"
	case err != nil:
		p.Refuse = "too_few"
	case p.Then.Capacity < p.Need:
		p.Refuse = "no_room"
	case goal == d.goal[req.Pool] && len(req.Disks)+len(req.Devids) == 0:
		p.Refuse = "nothing"
	}
	return p, members, nil
}

// tick: the work of a pool is over after a minute.
func (d *demoPools) tick() {
	for name, at := range d.began {
		h := d.health[name]
		done := min(time.Since(at).Seconds()/demoWork.Seconds(), 1)
		switch {
		case done >= 1:
			h.State, h.Rebuild, h.Change = storage.HealthOK, -1, nil
			for i := range h.Members {
				h.Members[i].State = storage.MemberOK
			}
			delete(d.began, name)
		case h.Change != nil:
			h.Change.Progress = done
		default:
			h.Rebuild = done
		}
		d.health[name] = h
	}
}

// do answers what the demo plays itself; false: the plain answers of demoStorage.
func (d *demoPools) do(req privhelper.Request, arch *fakeArchives) (r privhelper.Response, ok bool, err error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.tick()
	switch req.Op {
	case privhelper.OpPoolStatus:
		r.Health, r.CanEncrypt = maps.Clone(d.health), true
	case privhelper.OpPoolFound:
		r.Found = d.found
	case privhelper.OpPoolCreate:
		if _, there := d.pool(req.Pool); there {
			return r, true, demoRefuse("name_taken")
		}
		var ms []storage.Member
		for i, dev := range req.Disks {
			ms = append(ms, storage.Member{Device: dev, Devid: i + 1, State: storage.MemberOK})
		}
		p, err := storage.Compute(req.Goal, d.sizes(ms))
		if err != nil {
			return r, true, err
		}
		time.Sleep(2 * time.Second)
		d.take(req.Disks)
		d.health[req.Pool], d.goal[req.Pool] = storage.Health{State: storage.HealthOK, Rebuild: -1, Members: ms}, req.Goal
		demoPoolSizes[req.Pool] = [2]uint64{p.Capacity, p.Capacity - 2e9}
		r.Plan = &p
		if req.Encrypt {
			r.RecoveryKey = demoKey
		}
		return r, true, d.writeUnit(req.Pool, "", p.Layout.Describe(), req.Encrypt)
	case privhelper.OpPoolReplace:
		h := d.health[req.Pool]
		i := slices.IndexFunc(h.Members, func(m storage.Member) bool { return m.State != storage.MemberOK })
		if i < 0 {
			return r, true, demoRefuse("nothing")
		}
		d.take(req.Disks)
		h.Members[i].Device, h.Members[i].State = req.Disks[0], storage.MemberRebuilding
		h.State, h.Rebuild = storage.HealthRebuilding, 0
		d.health[req.Pool], d.began[req.Pool] = h, time.Now()
		r.Health = maps.Clone(d.health)
	case privhelper.OpPoolPlan, privhelper.OpPoolChange:
		p, members, err := d.plan(req)
		r.ChangePlan = &p
		if err != nil || req.Op == privhelper.OpPoolPlan {
			return r, true, err
		}
		if p.Refuse != "" {
			return r, true, demoRefuse(p.Refuse)
		}
		x, _ := d.pool(req.Pool)
		h := d.health[req.Pool]
		phase := storage.PhaseSpread
		if len(req.Devids) > 0 {
			phase = storage.PhaseRemove
		} else if p.Now.Goal != p.Then.Goal {
			phase = storage.PhaseConvert
		}
		d.take(req.Disks)
		h.State, h.Members = storage.HealthChanging, members
		h.Change = &storage.Changing{Change: storage.Change{Goal: p.Then.Goal, Phase: phase, Started: time.Now()}, CanCancel: true}
		used := p.Used
		d.health[req.Pool], d.goal[req.Pool], d.began[req.Pool] = h, p.Then.Goal, time.Now()
		demoPoolSizes[req.Pool] = [2]uint64{p.Then.Capacity, p.Then.Capacity - used}
		return r, true, d.writeUnit(req.Pool, x.Title, p.Then.Layout, x.Encrypted)
	case privhelper.OpPoolChangeCancel, privhelper.OpPoolChangeRetry:
		h := d.health[req.Pool]
		if h.Change != nil {
			h.Change.Error, h.Change.Back, h.Change.CanCancel = "", req.Op == privhelper.OpPoolChangeCancel, false
			d.health[req.Pool], d.began[req.Pool] = h, time.Now()
		}
	case privhelper.OpPoolTitle:
		x, _ := d.pool(req.Pool)
		return r, true, d.writeUnit(req.Pool, req.Title, x.Layout, x.Encrypted)
	case privhelper.OpPoolContents:
		c := privhelper.PoolContents{Folders: []string{}, Copies: []string{}, Apps: []string{}}
		if req.Pool == "media" {
			c = privhelper.PoolContents{Folders: []string{"Документи", "Projects"}, Versions: 27, Copies: []string{"B2"}, Apps: []string{"Immich"},
				Media:  privhelper.Part{Files: 1204, Bytes: 2_900e9, Names: []string{"Films", "Serials"}},
				Photos: privhelper.Part{Files: 41280, Bytes: 310e9, More: true}, Shares: privhelper.Part{Files: 3120, Bytes: 41e9}}
		}
		if req.Pool == "safe" {
			c.Photos = privhelper.Part{Files: 9120, Bytes: 2_600e9}
			c.Shares = privhelper.Part{Files: 840, Bytes: 190e9}
		}
		r.Contents = &c
	case privhelper.OpPoolDetach, privhelper.OpPoolErase:
		x, _ := d.pool(req.Pool)
		f := storage.Found{UUID: "demo-" + req.Pool, Name: req.Pool, Encrypted: x.Encrypted}
		for _, m := range d.health[req.Pool].Members {
			if dev := strings.TrimRight(m.Device, "0123456789"); dev != "" {
				f.Disks = append(f.Disks, storage.OldDisk{Device: dev, Size: d.size[dev]})
				if req.Op == privhelper.OpPoolErase {
					d.free = append(d.free, dev)
				}
			}
		}
		if req.Op == privhelper.OpPoolDetach {
			d.found = append(d.found, f)
		}
		delete(d.health, req.Pool)
		return r, true, os.Remove(demoUnit(req.Pool))
	case privhelper.OpPoolKey:
		if h := d.health[req.Pool]; h.State != storage.HealthOK {
			return r, true, demoRefuse("degraded")
		}
		r.RecoveryKey = demoKey
	case privhelper.OpPoolAttach:
		i := slices.IndexFunc(d.found, func(f storage.Found) bool { return f.UUID == req.UUID })
		if i < 0 {
			return r, true, demoRefuse("refused")
		}
		f := d.found[i]
		switch {
		case f.NeedsKey && req.Key == "":
			return r, true, demoRefuse(storage.RefuseKeyNeeded)
		case f.NeedsKey && !strings.EqualFold(req.Key, demoKey):
			return r, true, demoRefuse(storage.RefuseKeyWrong)
		case f.NeedsKey && !req.Exposed:
			return r, true, demoRefuse(storage.RefuseKeyExposed)
		}
		var ms []storage.Member
		for n, x := range f.Disks {
			ms = append(ms, storage.Member{Device: x.Device, Devid: n + 1, State: storage.MemberOK})
		}
		d.found = slices.Delete(d.found, i, i+1)
		d.health[req.Pool], d.goal[req.Pool] = storage.Health{State: storage.HealthOK, Rebuild: -1, Members: ms}, storage.GoalMaxSpace
		demoPoolSizes[req.Pool] = [2]uint64{2e12, 11e11}
		return r, true, d.writeUnit(req.Pool, "", "btrfs single/dup", f.Encrypted)
	case privhelper.OpArchiveCreate, privhelper.OpArchiveAdd:
		if arch == nil {
			return r, false, nil
		}
		r, err = arch.Do(req)
		i := slices.IndexFunc(arch.list, func(a archive.Status) bool { return a.Name == req.Pool })
		if err != nil || i < 0 {
			return r, true, err
		}
		a := &arch.list[i]
		for _, dev := range req.Disks {
			x := archive.DiskStatus{Disk: archive.Disk{Slot: fmt.Sprintf("d%d", len(a.Disks)), Size: d.size[dev]}, Device: dev, Free: d.size[dev], State: archive.DiskOK}
			if len(a.Disks) == 0 {
				x.Slot, x.Free = "parity", 0
			} else {
				a.Size, a.Free = a.Size+x.Size, a.Free+x.Free
			}
			a.Disks = append(a.Disks, x)
		}
		d.take(req.Disks)
		r.Archives = arch.list
	case privhelper.OpArchiveReplace:
		if arch == nil {
			return r, false, nil
		}
		if r, err = arch.Do(req); err == nil {
			d.take(req.Disks)
		}
		return r, true, err
	default:
		return r, false, nil
	}
	return r, true, nil
}
