// SPDX-License-Identifier: MPL-2.0

package kit_test

import (
	"bytes"
	"compress/gzip"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/DenisHumen/kinolune/distro/console/kit"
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
		has, err := glyphs(filepath.Join(dir, name+".psf.gz"))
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

// glyphs are the characters of a PSF font (psf(5)-style, versions 1 and 2).
func glyphs(path string) (map[rune]bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	z, err := gzip.NewReader(f)
	if err != nil {
		return nil, err
	}
	b, err := io.ReadAll(z)
	if err != nil {
		return nil, err
	}
	out := map[rune]bool{}
	switch {
	case len(b) > 4 && b[0] == 0x36 && b[1] == 0x04:
		n := 256
		if b[2]&1 != 0 {
			n = 512
		}
		start := 4 + n*int(b[3])
		if b[2]&6 == 0 || start > len(b) {
			return nil, errors.New("no table of characters")
		}
		for t := b[start:]; len(t) >= 2; t = t[2:] {
			if u := binary.LittleEndian.Uint16(t); u < 0xFFFE {
				out[rune(u)] = true
			}
		}
	case len(b) > 32 && bytes.Equal(b[:4], []byte{0x72, 0xb5, 0x4a, 0x86}):
		u := func(i int) int { return int(binary.LittleEndian.Uint32(b[i:])) }
		start := u(8) + u(16)*u(20)
		if u(12)&1 == 0 || start > len(b) {
			return nil, errors.New("no table of characters")
		}
		for _, entry := range bytes.Split(b[start:], []byte{0xFF}) {
			alone, _, _ := bytes.Cut(entry, []byte{0xFE}) // then come sequences
			for len(alone) > 0 {
				r, n := utf8.DecodeRune(alone)
				out[r] = true
				alone = alone[n:]
			}
		}
	default:
		return nil, errors.New("not a PSF font")
	}
	return out, nil
}
