// SPDX-License-Identifier: MPL-2.0

package server

import (
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/archive"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// fakeArchives plays the storage helper for media archives, with state: the
// tests and the demo walk through it.
type fakeArchives struct {
	list  []archive.Status
	found []archive.Found
	asked []privhelper.Request
	err   error
}

func demoArchives(e *env) *fakeArchives {
	gb := func(n uint64) uint64 { return n * 1e9 }
	disk := func(slot, uuid, dev string, size, free uint64, state string) archive.DiskStatus {
		return archive.DiskStatus{Disk: archive.Disk{Slot: slot, UUID: uuid, Size: size}, Device: dev, Free: free, State: state}
	}
	mk := func(name, title, state string, size, free uint64, last archive.State, disks ...archive.DiskStatus) archive.Status {
		x := archive.Status{Archive: archive.Archive{Name: name, Title: title}, State: state, Size: size, Free: free, Progress: -1, Last: last, Disks: disks}
		for _, d := range disks {
			x.Archive.Disks = append(x.Archive.Disks, d.Disk)
		}
		return x
	}
	night := time.Now().Add(-9 * time.Hour)
	f := &fakeArchives{list: []archive.Status{
		mk("films", "Films", archive.StateOK, gb(12000), gb(3400), archive.State{LastSync: night, LastCheck: night.AddDate(0, 0, -3)},
			disk("parity", "fa0", "/dev/sdm", gb(8000), 0, archive.DiskOK), disk("d1", "fa1", "/dev/sdn", gb(8000), gb(1400), archive.DiskOK), disk("d2", "fa2", "/dev/sdo", gb(4000), gb(2000), archive.DiskOK)),
		mk("shows", "", archive.StateHeld, gb(4000), gb(3100), archive.State{LastSync: night.AddDate(0, 0, -1), Held: 412},
			disk("parity", "fb0", "/dev/sdp", gb(4000), 0, archive.DiskOK), disk("d1", "fb1", "/dev/sdq", gb(4000), gb(3100), archive.DiskOK)),
		mk("music", "Music", archive.StateDegraded, gb(2000), gb(900), archive.State{LastSync: night},
			disk("parity", "fc0", "/dev/sdr", gb(4000), 0, archive.DiskOK), disk("d1", "fc1", "", gb(4000), 0, archive.DiskMissing), disk("d2", "fc2", "/dev/sds", gb(2000), gb(900), archive.DiskOK)),
	}, found: []archive.Found{{Archive: archive.Archive{Name: "old", Title: "Old films", Disks: []archive.Disk{{Slot: "parity", UUID: "fd0", Size: gb(3000)}, {Slot: "d1", UUID: "fd1", Size: gb(3000)}}}}}}
	e.srv.archives = func() []archive.Archive {
		out := make([]archive.Archive, len(f.list))
		for i, a := range f.list {
			out[i] = a.Archive
		}
		return out
	}
	if d, ok := e.srv.Storage.(*demoStorage); ok {
		d.arch = f
	}
	return f
}

func (f *fakeArchives) Do(req privhelper.Request) (privhelper.Response, error) {
	if req.Op != privhelper.OpArchives {
		f.asked = append(f.asked, req)
	}
	if f.err != nil && req.Op != privhelper.OpArchives {
		return privhelper.Response{}, f.err
	}
	i := slices.IndexFunc(f.list, func(a archive.Status) bool { return a.Name == req.Pool })
	switch req.Op {
	case privhelper.OpArchiveFound:
		return privhelper.Response{FoundArchives: f.found}, nil
	case privhelper.OpArchiveCreate:
		f.list = append(f.list, archive.Status{Archive: archive.Archive{Name: req.Pool}, State: archive.StateOK, Progress: -1, Disks: []archive.DiskStatus{}})
	case privhelper.OpArchiveAttach:
		a := f.found[0].Archive
		a.Name = req.Pool
		f.list, f.found = append(f.list, archive.Status{Archive: a, State: archive.StateOK, Progress: -1, Disks: []archive.DiskStatus{}}), nil
	case privhelper.OpArchiveReplace:
		a := &f.list[i]
		a.State, a.Job, a.Progress, a.Last.Restore = archive.StateRestoring, archive.JobRestore, 0.42, req.Slot
		for j := range a.Disks {
			if a.Disks[j].Slot == req.Slot {
				a.Disks[j].State, a.Disks[j].Device = archive.DiskFilling, req.Disks[0]
			}
		}
	case privhelper.OpArchiveTitle:
		f.list[i].Title = req.Title
	case privhelper.OpArchiveSync:
		a := &f.list[i]
		a.State, a.Job, a.Progress, a.Last.Held = archive.StateProtecting, archive.JobSync, 0.1, 0
	case privhelper.OpArchiveDetach, privhelper.OpArchiveErase:
		f.list = slices.Delete(f.list, i, i+1)
	}
	return privhelper.Response{Archives: f.list}, nil
}

// The way of an archive through the API (DIST-023): what the helper is asked,
// what needs the password, and that a refusal keeps its reason.
func TestArchives(t *testing.T) {
	e := demoEnv(t)
	f := demoArchives(e)
	c := e.admin()
	const api = "/api/v1/storage/archives"
	st := c.do("GET", "/api/v1/storage", nil)
	want(t, st, 200, "")
	if got := st.body["archives"].([]any); len(got) != 3 || got[1].(map[string]any)["state"] != "held" {
		t.Fatalf("%s", st.raw)
	}
	if goals := st.body["goals"].([]any); goals[len(goals)-1] != GoalArchive {
		t.Errorf("goals %v", goals)
	}
	free := st.body["disks"].([]any)
	if len(free) == 0 {
		t.Fatal("no free disk in the demo")
	}
	disk := free[0].(map[string]any)["id"].(string)
	pw := map[string]any{"admin_password": "correct horse"}
	with := func(more map[string]any) map[string]any {
		for k, v := range pw {
			more[k] = v
		}
		return more
	}

	// One disk is not an archive: the reason is a code the pages know.
	r := c.do("POST", "/api/v1/storage/plan", map[string]any{"goal": GoalArchive, "disks": []string{disk}})
	want(t, r, 400, "bad_request")
	if r.body["message"] != "archive_few_disks" {
		t.Errorf("%s", r.raw)
	}

	want(t, c.do("PUT", api+"/films", map[string]any{"title": "Кино"}), 200, "")
	want(t, c.do("PUT", api+"/films", map[string]any{"title": strings.Repeat("x", 200)}), 400, "bad_request")
	want(t, c.do("POST", api+"/films/add", map[string]any{"disk": disk}), 400, "")
	want(t, c.do("POST", api+"/films/add", with(map[string]any{"disk": "nope"})), 400, "")
	want(t, c.do("POST", api+"/films/add", with(map[string]any{"disk": disk})), 202, "")
	want(t, c.do("POST", api+"/music/replace", with(map[string]any{"disk": disk, "slot": "d1"})), 202, "")
	want(t, c.do("POST", api+"/films/sync", map[string]any{}), 202, "")
	want(t, c.do("POST", api+"/shows/sync", map[string]any{"forget": true}), 400, "")
	want(t, c.do("POST", api+"/shows/sync", with(map[string]any{"forget": true})), 202, "")
	want(t, c.do("DELETE", api+"/films", with(map[string]any{"confirm": "films"})), 400, "bad_request") // it is called «Кино»
	want(t, c.do("DELETE", api+"/films", with(map[string]any{"confirm": "Кино"})), 200, "")
	want(t, c.do("POST", api+"/shows/detach", pw), 200, "")
	want(t, c.do("GET", api+"/found", nil), 200, "")
	want(t, c.do("POST", api+"/attach", with(map[string]any{"uuid": "fd0", "name": "Bad name"})), 400, "bad_request")
	want(t, c.do("POST", api+"/attach", with(map[string]any{"uuid": "fd0", "name": "old"})), 201, "")

	var ops []string
	for _, q := range f.asked {
		ops = append(ops, q.Op+" "+q.Pool+" "+q.Slot)
		if q.Op == privhelper.OpArchiveAdd && (len(q.Disks) != 1 || !strings.HasPrefix(q.Disks[0], "/dev/")) {
			t.Errorf("the helper got %v", q.Disks)
		}
		if q.Op == privhelper.OpArchiveSync && q.Erase != (q.Pool == "shows") {
			t.Errorf("%s: anyway %v", q.Pool, q.Erase)
		}
	}
	if got := strings.Join(ops, "; "); got != "archive_title films ; archive_add films ; archive_replace music d1; archive_sync films ; archive_sync shows ; archive_erase films ; archive_detach shows ; archive_found  ; archive_attach old " {
		t.Errorf("the helper was asked: %s", got)
	}

	// Files that come back hold a restart, as the work on a pool does.
	if in := e.srv.poolWork(t.Context()); !slices.ContainsFunc(in, func(x system.Inhibitor) bool { return strings.HasPrefix(x.Why, "Music") }) {
		t.Errorf("inhibitors %v", in)
	}
}
