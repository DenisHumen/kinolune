// SPDX-License-Identifier: MPL-2.0

package main

import (
	"encoding/binary"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func names(fs []screenFont) (out []string) {
	for _, f := range fs {
		out = append(out, f.name)
	}
	return out
}

func TestTextSizes(t *testing.T) {
	for _, c := range []struct {
		w, h  int
		fit   int
		first string
	}{
		{640, 400, 1, "ter-v16n"}, {720, 400, 1, "ter-v16n"}, {1024, 768, 2, "ter-v16n"}, {1280, 800, 3, "ter-v16n"},
		{1920, 1080, 3, "ter-v24n"}, {3840, 2160, 3, "ter-v32n"}, {320, 200, 0, ""},
	} {
		fonts := fitting(c.w, c.h)
		f, ok := firstFont(fonts, "", c.w)
		if len(fonts) != c.fit || f.name != c.first || ok != (c.first != "") {
			t.Errorf("%dx%d: %v, first %v", c.w, c.h, names(fonts), f)
		}
	}
	fonts := fitting(1920, 1080)
	if f, _ := firstFont(fonts, "ter-v32n", 1920); f.name != "ter-v32n" {
		t.Error("the choice is forgotten:", f)
	}
	// What was saved on a bigger screen, or by nobody, is not taken.
	if f, _ := firstFont(fitting(1024, 768), "ter-v32n", 1024); f.name != "ter-v16n" {
		t.Error(f)
	}
	now, seen := "ter-v24n", []string{}
	for range 3 {
		f, ok := nextFont(fonts, now)
		if !ok {
			t.Fatal("no next")
		}
		now, seen = f.name, append(seen, f.name)
	}
	if !slices.Equal(seen, []string{"ter-v32n", "ter-v16n", "ter-v24n"}) {
		t.Error(seen)
	}
}

// BUG-964: the driver of the graphics card takes the screen over from the firmware when this program
// is already there; the kernel drops the font then, and every Cyrillic letter was a black square.
func TestFontIsKept(t *testing.T) {
	t.Setenv("STATE_DIRECTORY", t.TempDir())
	w, h, sets := 1920, 1080, 0
	kernel := shape{8, 16, 256}
	is := kernel
	// The kernel tells whole letters only: 1920x1080 is 1920x1072 in letters of 16 dots.
	dots := func() (int, int, error) { return w / is.w * is.w, h / is.h * is.h, nil }
	next, keep := sizes(dots, func() (shape, error) { return is, nil },
		func(f screenFont) (shape, error) { sets++; is = shape{f.w, f.h, 512}; return is, nil })
	if is.h != 24 || keep() || sets != 1 {
		t.Fatal("begin:", is, sets)
	}
	is = kernel
	if !keep() || is != (shape{12, 24, 512}) || keep() {
		t.Error("the font is lost:", is)
	}
	if !next() || is.h != 32 {
		t.Error("F9:", is)
	}
	is = kernel
	if !keep() || is.h != 32 {
		t.Error("the size of F9 is lost:", is)
	}
	is, w, h = kernel, 1280, 800 // 32 dots fit exactly
	if keep(); is.h != 32 {
		t.Error("1280x800:", is)
	}
	for _, want := range []int{16, 24, 32} {
		if !next() || is.h != want {
			t.Errorf("F9 on 1280x800: %v, not %d", is, want)
		}
	}
	is, w, h = kernel, 1024, 768 // the driver has taken another resolution
	if !keep() || is != (shape{8, 16, 512}) {
		t.Error("on a smaller screen:", is)
	}
}

// A server that was started without a monitor: the kernel has a text screen only once one is plugged in.
func TestFontOfALateMonitor(t *testing.T) {
	t.Setenv("STATE_DIRECTORY", t.TempDir())
	var is shape
	none := error(errFont)
	next, keep := sizes(func() (int, int, error) { return 1920, 1080, none }, func() (shape, error) { return is, none },
		func(f screenFont) (shape, error) { is = shape{f.w, f.h, 512}; return is, none })
	if next == nil || next() || keep() {
		t.Fatal("no screen yet")
	}
	is, none = shape{8, 16, 256}, nil
	if !keep() || is.h != 24 || keep() {
		t.Error("the monitor is there, the font is not:", is)
	}
	if !next() || is.h != 32 {
		t.Error("F9:", is)
	}
}

func TestParseFont(t *testing.T) {
	b := []byte{0x72, 0xb5, 0x4a, 0x86}
	for _, n := range []uint32{0, 32, 1, 2, 6, 3, 12} { // two pictures of 12x3
		b = binary.LittleEndian.AppendUint32(b, n)
	}
	b = append(b, 1, 2, 3, 4, 5, 6, 11, 12, 13, 14, 15, 16)
	b = append(b, "Aб\xfeA\u0301\xff"...)
	b = append(b, "─\xff"...)
	f, err := parseFont(b)
	if err != nil || f.w != 12 || f.h != 3 || f.count != 2 || len(f.pictures) != 2*2*32 || f.pictures[5] != 6 || f.pictures[64] != 11 {
		t.Fatalf("%+v %v", f, err)
	}
	if !slices.Equal(f.chars, []pair{{'A', 0}, {'б', 0}, {'─', 1}}) {
		t.Error(f.chars)
	}
	old := append([]byte{0x36, 0x04, 2, 1}, make([]byte, 256)...)
	for i := range 256 {
		old = binary.LittleEndian.AppendUint16(old, uint16(i))
		old = binary.LittleEndian.AppendUint16(old, 0xFFFF)
	}
	if f, err := parseFont(old); err != nil || f.w != 8 || f.count != 256 || len(f.chars) != 256 || f.chars[200] != (pair{200, 200}) {
		t.Error(f.chars, err)
	}
	for i := range len(b) - 3 { // cut short anywhere
		if _, err := parseFont(b[:i]); err == nil {
			t.Error("a broken font was taken:", i)
		}
	}
	// The real ones, in the build of the image.
	if dir := os.Getenv("KINOLUNE_CONSOLE_FONTS"); dir != "" {
		for _, s := range screenFonts {
			if f, err := readFont(filepath.Join(dir, s.name+".psf.gz")); err != nil || f.w != s.w || f.h != s.h || len(f.chars) < 400 {
				t.Errorf("%s: %dx%d, %d characters, %v", s.name, f.w, f.h, len(f.chars), err)
			}
		}
	}
}
