// SPDX-License-Identifier: MPL-2.0

package main

import (
	"os"
	"path/filepath"
	"runtime"
	"unsafe"

	"golang.org/x/sys/unix"
)

// linux/kd.h
const (
	kdFontOp      = 0x4B72
	pioUnimap     = 0x4B67
	pioUnimapClr  = 0x4B68
	kdFontOpSet   = 0
	kdFontOpGet   = 1
	fontMaxGlyphs = 512
)

type consoleFontOp struct {
	op, flags, width, height, count uint32
	data                            unsafe.Pointer
}

type unimapDesc struct {
	count   uint16
	entries unsafe.Pointer
}

func ioctl(f *os.File, req uintptr, arg unsafe.Pointer) error {
	if _, _, e := unix.Syscall(unix.SYS_IOCTL, f.Fd(), req, uintptr(arg)); e != 0 {
		return e
	}
	return nil
}

// dots is the size of the screen of a Linux console, by its font now.
func dots(tty *os.File) (w, h int, err error) {
	ws, err := unix.IoctlGetWinsize(int(tty.Fd()), unix.TIOCGWINSZ)
	if err != nil {
		return 0, 0, err
	}
	op := consoleFontOp{op: kdFontOpGet, width: 32, height: 32, count: fontMaxGlyphs}
	if err := ioctl(tty, kdFontOp, unsafe.Pointer(&op)); err != nil {
		return 0, 0, err
	}
	return int(ws.Col) * int(op.width), int(ws.Row) * int(op.height), nil
}

// setFont of the terminal. The kernel then gives it another number of lines
// and tells the program by SIGWINCH.
func setFont(tty *os.File, f psf2) error {
	op := consoleFontOp{op: kdFontOpSet, width: uint32(f.w), height: uint32(f.h), count: uint32(f.count), data: unsafe.Pointer(&f.pictures[0])}
	if err := ioctl(tty, kdFontOp, unsafe.Pointer(&op)); err != nil {
		return err
	}
	runtime.KeepAlive(f.pictures)
	var hint [3]uint16
	if err := ioctl(tty, pioUnimapClr, unsafe.Pointer(&hint)); err != nil {
		return err
	}
	if len(f.chars) == 0 {
		return nil
	}
	d := unimapDesc{count: uint16(len(f.chars)), entries: unsafe.Pointer(&f.chars[0])}
	err := ioctl(tty, pioUnimap, unsafe.Pointer(&d))
	runtime.KeepAlive(f.chars)
	return err
}

// textSize sets the font the screen begins with and returns what F9 does; nil
// when this terminal cannot change its font or has room for one only.
func textSize(tty *os.File) func() bool {
	w, h, err := dots(tty)
	if err != nil {
		return nil
	}
	fonts := fitting(w, h)
	use := func(f screenFont) bool {
		p, err := readFont(filepath.Join(fontDir, f.name+".psf.gz"))
		return err == nil && setFont(tty, p) == nil
	}
	now := ""
	if f, ok := firstFont(fonts, savedFont(), w); ok && use(f) {
		now = f.name
	}
	if now == "" || len(fonts) < 2 {
		return nil
	}
	return func() bool {
		f, ok := nextFont(fonts, now)
		if !ok || !use(f) {
			return false
		}
		now = f.name
		saveFont(now)
		return true
	}
}
