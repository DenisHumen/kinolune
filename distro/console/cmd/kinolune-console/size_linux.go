// SPDX-License-Identifier: MPL-2.0

package main

import (
	"fmt"
	"os"
	"time"

	"github.com/charmbracelet/x/term"
	"golang.org/x/sys/unix"
)

// askSize asks a terminal on a serial port for its size, which the port does
// not tell by itself, and gives it to the kernel. Without an answer in half a
// second it is 80x24.
func askSize(in, out *os.File) {
	if ws, err := unix.IoctlGetWinsize(int(out.Fd()), unix.TIOCGWINSZ); err != nil || ws.Col > 0 && ws.Row > 0 {
		return
	}
	w, h := 80, 24
	if was, err := term.MakeRaw(in.Fd()); err == nil {
		// The cursor goes as far as it can and says where it is.
		fmt.Fprint(out, "\x1b7\x1b[999;999H\x1b[6n\x1b8")
		if x, y, ok := cursor(readFor(in, 500*time.Millisecond)); ok {
			w, h = x, y
		}
		_ = term.Restore(in.Fd(), was)
	}
	_ = unix.IoctlSetWinsize(int(out.Fd()), unix.TIOCSWINSZ, &unix.Winsize{Col: uint16(w), Row: uint16(h)})
}

// readFor reads up to the R that ends the answer.
func readFor(in *os.File, limit time.Duration) string {
	var got []byte
	end := time.Now().Add(limit)
	for {
		left := time.Until(end)
		if left <= 0 || len(got) > 64 {
			return string(got)
		}
		fds := []unix.PollFd{{Fd: int32(in.Fd()), Events: unix.POLLIN}}
		n, err := unix.Poll(fds, int(left.Milliseconds())+1)
		if err == unix.EINTR {
			continue
		}
		if err != nil || n == 0 {
			return string(got)
		}
		b := make([]byte, 1)
		if k, err := unix.Read(int(in.Fd()), b); err != nil || k == 0 {
			return string(got)
		}
		got = append(got, b[0])
		if b[0] == 'R' {
			return string(got)
		}
	}
}
