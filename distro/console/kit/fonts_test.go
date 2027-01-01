// SPDX-License-Identifier: MPL-2.0

package kit_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/DenisHumen/kinolune/distro/console/kit"
	"github.com/DenisHumen/kinolune/distro/console/kit/kittest"
)

// TestFonts: every character of the screens is in the fonts of the server's
// own screen. The image build runs it on the fonts it installs:
// KINOLUNE_CONSOLE_FONTS is their directory.
func TestFonts(t *testing.T) {
	dir := os.Getenv("KINOLUNE_CONSOLE_FONTS")
	if dir == "" {
		t.Skip("KINOLUNE_CONSOLE_FONTS is not set")
	}
	used := map[rune]string{}
	add := func(from, s string) {
		for _, r := range s {
			if r > ' ' {
				used[r] = from
			}
		}
	}
	golden, _ := filepath.Glob("../testdata/golden/*.txt")
	langs, _ := filepath.Glob("../../i18n/*.json")
	if len(golden) == 0 || len(langs) != 3 {
		t.Fatal("no screens or no texts")
	}
	for _, f := range append(golden, langs...) {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.HasSuffix(f, ".json") {
			add(f, kit.Console(strings.ReplaceAll(string(b), "␛", ""))) // ␛ stands for ESC
			continue
		}
		var texts map[string]any
		if err := json.Unmarshal(b, &texts); err != nil {
			t.Fatal(err)
		}
		for k, v := range texts {
			if strings.HasPrefix(k, "tui.") || strings.HasPrefix(k, "err.") {
				s, _ := json.Marshal(v)
				add(f+" "+k, string(s))
			}
		}
	}
	for _, name := range []string{"ter-v16n", "ter-v24n", "ter-v32n"} {
		has, err := kittest.FontRunes(filepath.Join(dir, name+".psf.gz"))
		if err != nil {
			t.Fatal(name, err)
		}
		for r, from := range used {
			if !has[r] {
				t.Errorf("%s has no %q (%U), used in %s", name, r, r, from)
			}
		}
	}
}
