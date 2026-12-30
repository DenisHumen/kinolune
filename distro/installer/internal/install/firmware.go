// SPDX-License-Identifier: MPL-2.0

package install

import (
	"errors"
	"os"
	"path/filepath"
)

// ErrBIOS refuses a machine started in the old BIOS mode (BUG-426): the disk
// layout has no BIOS boot partition, so the bootloader step would fail after
// the disk is already erased.
var ErrBIOS = errors.New("this computer was started in the old BIOS mode, and Kinolune OS needs UEFI; " +
	"turn UEFI on (Proxmox: Hardware - BIOS - OVMF; VirtualBox: System - Enable EFI) and start the installer again; " +
	"nothing was written")

// UEFI tells whether the running system (root "/") was started by UEFI.
func UEFI(root string) bool {
	st, err := os.Stat(filepath.Join(root, "sys", "firmware", "efi"))
	return err == nil && st.IsDir()
}
