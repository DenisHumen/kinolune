// SPDX-License-Identifier: MPL-2.0

package desktop

import (
	"os"
	"path/filepath"
	"testing"
)

func TestIsDesktop(t *testing.T) {
	p := filepath.Join(t.TempDir(), "os-release")
	for body, want := range map[string]bool{
		"ID=kinolune-os\nVARIANT=\"Desktop\"\nVARIANT_ID=desktop\n": true,
		"ID=kinolune-os\nVARIANT_ID=nas\n":                          false,
		"ID=fedora\n":                                               false,
	} {
		_ = os.WriteFile(p, []byte(body), 0o644)
		if got := isDesktop(p); got != want {
			t.Errorf("%q: %v", body, got)
		}
	}
	if isDesktop(p + "-none") {
		t.Error("without os-release")
	}
}

func TestFolders(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings.json")
	if f, err := Folders(p); err != nil || f != nil {
		t.Error("never turned on:", f, err)
	}
	_ = os.WriteFile(p, []byte(`{"folders":[{"path":"/var/home/anna/Videos","name":"Videos","owner":1000,"content":"video"}],"keep_awake":true}`), 0o644)
	if f, err := Folders(p); err != nil || len(f) != 1 || f[0] != (Folder{"Videos", "video"}) {
		t.Error(f, err)
	}
	for _, name := range []string{"", "..", "a/b"} {
		_ = os.WriteFile(p, []byte(`{"folders":[{"name":"`+name+`"}]}`), 0o644)
		if _, err := Folders(p); err == nil {
			t.Errorf("%q taken", name)
		}
	}
}
