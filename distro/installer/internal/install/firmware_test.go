// SPDX-License-Identifier: MPL-2.0

package install

import (
	"os"
	"path/filepath"
	"testing"
)

func TestUEFI(t *testing.T) {
	root := t.TempDir()
	if UEFI(root) {
		t.Error("BIOS machine taken for UEFI")
	}
	if err := os.MkdirAll(filepath.Join(root, "sys", "firmware", "efi"), 0o755); err != nil {
		t.Fatal(err)
	}
	if !UEFI(root) {
		t.Error("UEFI machine taken for BIOS")
	}
}
