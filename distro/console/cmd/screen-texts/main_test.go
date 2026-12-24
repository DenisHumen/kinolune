// SPDX-License-Identifier: MPL-2.0

package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/i18n"
)

func TestWrite(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "screen")
	if err := write(dir); err != nil {
		t.Fatal(err)
	}
	for _, lang := range i18n.Langs {
		for name := range files {
			b, err := os.ReadFile(filepath.Join(dir, name+"."+lang))
			if err != nil {
				t.Fatal(err)
			}
			// agetty reads a backslash as a command.
			if strings.Contains(string(b), `\`) || !strings.HasSuffix(string(b), "\n") {
				t.Errorf("%s.%s: %q", name, lang, b)
			}
			for _, l := range strings.Split(string(b), "\n") {
				if kit.Width(l) > 80 {
					t.Errorf("%s.%s: %d cells: %s", name, lang, kit.Width(l), l)
				}
			}
			if (name == "asked" || name == "hint") && !strings.Contains(string(b), "menu") {
				t.Errorf("%s.%s does not name the command", name, lang)
			}
		}
	}
	// The scripts read these files.
	for _, f := range []string{"usr/libexec/alpha/kinolune-screen", "etc/profile.d/zz-kinolune-menu.sh"} {
		b, err := os.ReadFile(filepath.Join("..", "..", "..", "rootfs", f))
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(b), "/usr/share/kinolune-os/screen") {
			t.Errorf("%s does not read the texts", f)
		}
	}
}
