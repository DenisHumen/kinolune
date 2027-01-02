// SPDX-License-Identifier: MPL-2.0

package server

import (
	"context"
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/backup"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
	"github.com/DenisHumen/kinolune/distro/admin/internal/privhelper"
	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
	"github.com/DenisHumen/kinolune/distro/admin/internal/tasks"
)

// DIST-015: a pool may only be built on whole disks that hold no part of
// the OS, nothing mounted and no array; a USB stick is not offered.
func TestStorageCandidates(t *testing.T) {
	const gib = 1 << 30
	rep := system.DiskReport{Drives: []system.Drive{
		{ID: "nvme-system", Devices: []string{"/dev/nvme0n1"}, Size: 64 * gib, System: true},
		{ID: "ata-empty", Devices: []string{"/dev/sdb"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sdb"}}}, // UDisks lists the disk itself too
		{ID: "ata-old-data", Devices: []string{"/dev/sdc", "/dev/sdc1"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sdc"}, {Device: "/dev/sdc1", FSType: "ext4"}}},
		{ID: "ata-mounted", Devices: []string{"/dev/sdd"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sdd1", MountPoints: []string{"/run/media/x"}}}},
		{ID: "ata-in-array", Devices: []string{"/dev/sde"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sde", Usage: "raid"}}},
		{ID: "usb-stick", Devices: []string{"/dev/sdf"}, Size: 16 * gib, Removable: true},
		{ID: "ata-wiped-now", Devices: []string{"/dev/sdi"}, Size: 8 * gib, Erase: &tasks.Task{State: tasks.Running}},
		{ID: "ata-tiny", Devices: []string{"/dev/sdg"}, Size: 512 << 20},
		// The second disk of a btrfs mirror: its filesystem, not mounted here.
		{ID: "ata-mirror-2", Devices: []string{"/dev/sdh"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sdh", FSType: "btrfs", UUID: "pool-uuid"}}},
	}}
	got := candidates(rep, map[string]bool{"pool-uuid": true})
	var ids []string
	for _, c := range got {
		ids = append(ids, c.ID)
	}
	if len(got) != 2 || got[0].ID != "ata-empty" || got[1].ID != "ata-old-data" {
		t.Fatalf("candidates %v", ids)
	}
	if got[0].HasData || !got[1].HasData {
		t.Fatalf("has_data: %+v", got)
	}
}

// DIST-016: the notices of the store, newest first; marking one read.
func TestNoticesAPI(t *testing.T) {
	store := &notify.Store{Dir: t.TempDir()}
	n, _, err := store.Add(notify.Notice{Key: "raid:media", Code: notify.CodeRAIDDegraded, Level: notify.Critical})
	if err != nil {
		t.Fatal(err)
	}
	s := &Server{Notices: store}
	w := httptest.NewRecorder()
	s.notices(w, httptest.NewRequest("GET", "/api/v1/notices", nil), &auth.Session{User: "admin"})
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"code":"raid_degraded"`) {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	if err := store.MarkRead(n.ID); err != nil {
		t.Fatal(err)
	}
	list, _ := store.List()
	if !list[0].Read {
		t.Fatal("not read")
	}
	empty := &Server{}
	w = httptest.NewRecorder()
	empty.notices(w, httptest.NewRequest("GET", "/api/v1/notices", nil), &auth.Session{})
	if !strings.Contains(w.Body.String(), `"notices":[]`) {
		t.Fatalf("%s", w.Body)
	}
}

// BUG-875: a page asks for the storages every few seconds; the disks of the
// backups are not worth a helper process each time. What a person chooses is
// checked against a new answer.
func TestTakenDisksAskSeldom(t *testing.T) {
	now := time.Unix(1e9, 0)
	h := &countingHelper{fakeHelper: fakeHelper{resp: privhelper.Response{Backups: &privhelper.BackupState{
		Targets: []backup.View{{Target: backup.Target{ID: "b1", Spec: backup.Spec{Disk: "copies-uuid"}}}}}}}}
	s := &Server{Backups: h, Now: func() time.Time { return now }}
	r := httptest.NewRequest("GET", "/", nil)
	for range 3 {
		if !s.takenLately(r)["copies-uuid"] {
			t.Fatal("the disk of a backup looks free")
		}
		now = now.Add(10 * time.Second)
	}
	if h.asked != 1 {
		t.Fatalf("asked %d times in 20 s", h.asked)
	}
	if !s.takenDisks(r)["copies-uuid"] || h.asked != 2 {
		t.Fatalf("before a disk is erased nothing remembered counts: asked %d", h.asked)
	}
	now = now.Add(time.Hour)
	if s.takenLately(r); h.asked != 3 {
		t.Fatalf("an hour later: asked %d", h.asked)
	}
	// Without an answer there is nothing to remember.
	h.err, now = errors.New("busy"), now.Add(time.Hour)
	s.takenLately(r)
	if s.takenLately(r); h.asked != 5 {
		t.Fatalf("after an error: asked %d", h.asked)
	}
}

type countingHelper struct {
	fakeHelper
	asked int
}

func (c *countingHelper) Do(ctx context.Context, req privhelper.Request) (privhelper.Response, error) {
	c.asked++
	return c.fakeHelper.Do(ctx, req)
}
