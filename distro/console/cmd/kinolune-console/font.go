// SPDX-License-Identifier: MPL-2.0

package main

import (
	"bytes"
	"compress/gzip"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// The size of the text on the server's own screen (F9). The kernel lets a
// program change the font of the terminal that is its own, without rights.

const fontDir = "/usr/lib/kbd/consolefonts"

// screenFont is a font with all signs of our screens (kit/fonts_test.go).
type screenFont struct {
	name string
	w, h int
}

var screenFonts = []screenFont{{"ter-v16n", 8, 16}, {"ter-v24n", 12, 24}, {"ter-v32n", 16, 32}}

// fitting are the fonts that leave room for 80x24 on a screen of w x h dots.
func fitting(w, h int) []screenFont {
	return slices.DeleteFunc(slices.Clone(screenFonts), func(f screenFont) bool { return w/f.w < 80 || h/f.h < 24 })
}

// firstFont: the remembered one, else the biggest that still shows much:
// text of 16 dots cannot be read on a 4K television.
func firstFont(fonts []screenFont, saved string, w int) (screenFont, bool) {
	if len(fonts) == 0 {
		return screenFont{}, false
	}
	if i := slices.IndexFunc(fonts, func(f screenFont) bool { return f.name == saved }); i >= 0 {
		return fonts[i], true
	}
	best := fonts[0]
	for _, f := range fonts {
		if w/f.w >= 150 {
			best = f
		}
	}
	return best, true
}

func nextFont(fonts []screenFont, now string) (screenFont, bool) {
	if len(fonts) < 2 {
		return screenFont{}, false
	}
	return fonts[(slices.IndexFunc(fonts, func(f screenFont) bool { return f.name == now })+1)%len(fonts)], true
}

// shape of a font: enough to tell ours from the one of the kernel, which has 256 signs.
type shape struct{ w, h, count int }

// sizes is textSize with the terminal as functions: its size in dots, its font, another font.
func sizes(dots func() (int, int, error), font func() (shape, error), set func(screenFont) (shape, error)) (next, keep func() bool) {
	now, is := "", shape{}
	var fonts []screenFont // measured with the small font: of a bigger one a part of a letter is left over
	use := func(f screenFont, ok bool) bool {
		if !ok {
			return false
		}
		s, err := set(f)
		if err != nil {
			return false
		}
		now, is = f.name, s
		return true
	}
	begin := func(name string) bool {
		w, h, err := dots()
		if err != nil {
			return false
		}
		fonts = fitting(w, h)
		f, ok := firstFont(fonts, name, w)
		return use(f, ok)
	}
	begun := begin(savedFont())
	keep = func() bool {
		if s, err := font(); err != nil || s == is {
			return false
		}
		return begin(savedFont())
	}
	if begun && len(fonts) < 2 {
		return nil, keep
	}
	return func() bool {
		if !use(nextFont(fonts, now)) {
			return false
		}
		saveFont(now)
		return true
	}, keep
}

// fontFile is where the choice is kept: the unit gives the folder.
func fontFile() string {
	if d := os.Getenv("STATE_DIRECTORY"); d != "" {
		return filepath.Join(d, "font")
	}
	return ""
}

func savedFont() string {
	b, err := os.ReadFile(fontFile())
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func saveFont(name string) {
	if p := fontFile(); p != "" {
		_ = os.WriteFile(p, []byte(name+"\n"), 0o644) // only convenience
	}
}

// pair of a character and the number of its picture.
type pair struct{ char, glyph uint16 }

// psf2 is a font in the form of psfu, as the kernel wants it.
type psf2 struct {
	w, h, count int
	pictures    []byte // 32 lines each
	chars       []pair
}

// readFont reads a PSF font of version 2, or of version 1, which is 8 dots
// wide.
func readFont(path string) (psf2, error) {
	f, err := os.Open(path)
	if err != nil {
		return psf2{}, err
	}
	defer f.Close()
	z, err := gzip.NewReader(f)
	if err != nil {
		return psf2{}, err
	}
	b, err := io.ReadAll(io.LimitReader(z, 1<<20))
	if err != nil {
		return psf2{}, err
	}
	return parseFont(b)
}

var errFont = errors.New("not a font this program knows")

func parseFont(b []byte) (psf2, error) {
	var f psf2
	var start, size int
	one := false
	switch {
	case len(b) > 4 && b[0] == 0x36 && b[1] == 0x04 && b[2]&2 != 0:
		one = true
		f.w, f.h, f.count, start, size = 8, int(b[3]), 256, 4, int(b[3])
		if b[2]&1 != 0 {
			f.count = 512
		}
	case len(b) > 32 && bytes.Equal(b[:4], []byte{0x72, 0xb5, 0x4a, 0x86}):
		u := func(i int) int { return int(binary.LittleEndian.Uint32(b[i:])) }
		if u(12)&1 == 0 {
			return f, errFont
		}
		start, f.count, size, f.h, f.w = u(8), u(16), u(20), u(24), u(28)
	default:
		return f, errFont
	}
	row := (f.w + 7) / 8
	if f.w < 1 || f.w > 32 || f.h < 1 || f.h > 32 || f.count < 1 || f.count > 512 || size != row*f.h || start < 4 || start+f.count*size > len(b) {
		return f, errFont
	}
	f.pictures = make([]byte, f.count*row*32)
	for i := range f.count {
		copy(f.pictures[i*row*32:], b[start+i*size:][:size])
	}
	// Per picture its characters; a sequence of several is of no use here.
	t := b[start+f.count*size:]
	for i := 0; i < f.count; i++ {
		if one {
			for seq := false; len(t) >= 2; {
				c := binary.LittleEndian.Uint16(t)
				t = t[2:]
				if c == 0xFFFF {
					break
				}
				if seq = seq || c == 0xFFFE; !seq {
					f.chars = append(f.chars, pair{c, uint16(i)})
				}
			}
			continue
		}
		end := bytes.IndexByte(t, 0xFF)
		if end < 0 {
			return f, errFont
		}
		single, _, _ := bytes.Cut(t[:end], []byte{0xFE})
		for _, r := range string(single) {
			if r <= 0xFFFF && r != 0xFFFD {
				f.chars = append(f.chars, pair{uint16(r), uint16(i)})
			}
		}
		t = t[end+1:]
	}
	return f, nil
}
