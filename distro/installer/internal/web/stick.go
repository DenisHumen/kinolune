// SPDX-License-Identifier: MPL-2.0

package web

import (
	"context"
	"io"
	"os"
	"path/filepath"

	"github.com/DenisHumen/kinolune/distro/installer/internal/disks"
	"github.com/DenisHumen/kinolune/distro/installer/internal/install"
)

// PINFileName on a second USB stick holds a PIN of the person's own choice:
// a machine without a monitor cannot show one.
const PINFileName = "kinolune-pin.txt"

// The PIN of a stick has 6 to 12 digits.
const minPIN, maxPIN = 6, 12

// PINFromStick looks for the file on USB sticks. Only sticks with FAT or exFAT
// are opened, for reading: mounting anything else, read-only or not, may write
// to its journal, and the disks inside the machine are nobody's business here.
func PINFromStick(ctx context.Context, r install.Runner, list []disks.Disk, mnt string) string {
	for _, d := range list {
		if d.Transport != disks.TransportUSB || d.ExcludeReason == disks.ExcludeBootMedia {
			continue
		}
		parts := d.Partitions
		if len(parts) == 0 && d.FSType != "" {
			parts = []disks.Partition{{Path: d.Path, FSType: d.FSType}}
		}
		for _, p := range parts {
			if (p.FSType != "vfat" && p.FSType != "exfat") || len(p.Mountpoints) > 0 {
				continue
			}
			if os.MkdirAll(mnt, 0o700) != nil {
				return ""
			}
			if _, err := r.Run(ctx, install.Cmd{Name: "mount", Args: []string{"-t", p.FSType, "-o", "ro,nodev,nosuid,noexec", p.Path, mnt}}); err != nil {
				continue
			}
			pin := readPIN(filepath.Join(mnt, PINFileName))
			_, _ = r.Run(ctx, install.Cmd{Name: "umount", Args: []string{mnt}})
			if pin != "" {
				return pin
			}
		}
	}
	return ""
}

func readPIN(path string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, 256))
	if err != nil {
		return ""
	}
	if pin := digits(string(b)); len(pin) >= minPIN && len(pin) <= maxPIN {
		return pin
	}
	return ""
}
