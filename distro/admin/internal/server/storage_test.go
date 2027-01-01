// SPDX-License-Identifier: MPL-2.0

package server

import (
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/auth"
	"github.com/DenisHumen/kinolune/distro/admin/internal/notify"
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
