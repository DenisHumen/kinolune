// SPDX-License-Identifier: MPL-2.0

package kittest

import (
	"bytes"
	"compress/gzip"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"unicode/utf8"
)

// FontRunes are the characters of a PSF font (psf(5)-style, versions 1 and 2).
func FontRunes(path string) (map[rune]bool, error) {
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
