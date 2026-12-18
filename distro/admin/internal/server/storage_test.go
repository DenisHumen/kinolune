// SPDX-License-Identifier: MPL-2.0

package server

import (
	"testing"

	"github.com/DenisHumen/kinolune/distro/admin/internal/system"
)

// DIST-015: a pool may only be built on whole disks that hold no part of
// the OS, nothing mounted and no array; a USB stick is not offered.
func TestStorageCandidates(t *testing.T) {
	const gib = 1 << 30
	rep := system.DiskReport{Drives: []system.Drive{
		{ID: "nvme-system", Devices: []string{"/dev/nvme0n1"}, Size: 64 * gib, System: true},
		{ID: "ata-empty", Devices: []string{"/dev/sdb"}, Size: 8 * gib},
		{ID: "ata-old-data", Devices: []string{"/dev/sdc"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sdc1", FSType: "ext4"}}},
		{ID: "ata-mounted", Devices: []string{"/dev/sdd"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sdd1", MountPoints: []string{"/run/media/x"}}}},
		{ID: "ata-in-array", Devices: []string{"/dev/sde"}, Size: 8 * gib,
			Blocks: []system.Block{{Device: "/dev/sde", Usage: "raid"}}},
		{ID: "usb-stick", Devices: []string{"/dev/sdf"}, Size: 16 * gib, Removable: true},
		{ID: "ata-tiny", Devices: []string{"/dev/sdg"}, Size: 512 << 20},
	}}
	got := candidates(rep)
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
