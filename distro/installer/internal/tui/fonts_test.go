// SPDX-License-Identifier: MPL-2.0

package tui

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
)

// TestFont: the font of the live console has every character of the texts and
// of the screens drawn for it. The image build runs it on the font it installs:
// KINOLUNE_CONSOLE_FONTS is its directory.
func TestFont(t *testing.T) {
	dir := os.Getenv("KINOLUNE_CONSOLE_FONTS")
	if dir == "" {
		t.Skip("KINOLUNE_CONSOLE_FONTS is not set")
	}
	has, err := kittest.FontRunes(filepath.Join(dir, "ter-v16n.psf.gz"))
	if err != nil {
		t.Fatal(err)
	}
	check := func(from, s string) {
		for _, r := range kit.Console(s) {
			if r > ' ' && !has[r] {
				t.Errorf("no %q (%U), used in %s", r, r, from)
			}
		}
	}
	for k, v := range texts {
		for _, s := range v {
			check(k, s)
		}
	}
	screens, _ := filepath.Glob("testdata/golden/console-*.txt")
	if len(screens) == 0 {
		t.Fatal("no screens")
	}
	for _, f := range screens {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		check(f, string(b))
	}
}
