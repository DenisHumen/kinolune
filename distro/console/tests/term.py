# SPDX-License-Identifier: MPL-2.0
"""A small terminal for the tests of kinolune-console (DIST-039).

Runs a program in a pseudo-terminal and keeps its screen as text: the control
sequences Bubble Tea writes, nothing more. Standard library only.
"""

import fcntl
import os
import pty
import re
import select
import signal
import struct
import termios
import time

KEYS = {"enter": "\r", "esc": "\x1b", "tab": "\t", "up": "\x1b[A", "down": "\x1b[B", "space": " ", "ctrl-c": "\x03",
        "f3": "\x1bOR"}
SEQ = re.compile(r"\x1b(?:\[([?>=]?)([0-9;]*)([@-~])|\][^\x07\x1b]*(?:\x07|\x1b\\)|([ -/]*[0-Z\\-~]))")


class Failed(Exception):
    pass


class Terminal:
    def __init__(self, argv, cols=80, rows=24, env=None):
        self.cols, self.rows = cols, rows
        self.raw = b""
        self.rest = b""
        self.alt = False
        self.code = None
        self.clear()
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            # The size is set before the program starts, as a real terminal has it.
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
            os.execvpe(argv[0], argv, {**os.environ, **(env or {})})
        os.set_blocking(self.fd, False)

    def clear(self):
        self.cells = [[" "] * self.cols for _ in range(self.rows)]
        self.x = self.y = 0

    def screen(self):
        return "\n".join("".join(r).rstrip() for r in self.cells)

    def resize(self, cols, rows):
        self.cols, self.rows = cols, rows
        self.clear()
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        os.kill(self.pid, signal.SIGWINCH)

    def pump(self, wait):
        """Reads what the program wrote; False when there was nothing."""
        if not select.select([self.fd], [], [], wait)[0]:
            return False
        try:
            data = os.read(self.fd, 65536)
        except OSError:  # EIO: the program is gone
            data = b""
        if not data:
            time.sleep(0.05)
            return False
        self.raw += data
        data = self.rest + data
        # A character or a sequence may be cut in two.
        cut = len(data)
        esc = data.rfind(b"\x1b")
        if esc >= 0 and not SEQ.match(data[esc:].decode("utf-8", "ignore")):
            cut = esc
        while cut:
            try:
                text = data[:cut].decode("utf-8")
                break
            except UnicodeDecodeError as e:
                if e.end < cut:
                    raise
                cut = e.start
        else:
            text = ""
        self.rest = data[cut:]
        self.feed(text)
        return True

    def feed(self, text):
        i = 0
        while i < len(text):
            c = text[i]
            if c == "\x1b":
                m = SEQ.match(text, i)
                if not m:
                    raise Failed(f"unknown sequence {text[i:i + 12]!r}")
                i = m.end()
                if m[3]:
                    self.control(m[1], m[2], m[3])
                continue
            i += 1
            if c == "\r":
                self.x = 0
            elif c == "\n":
                self.y += 1
                if self.y == self.rows:
                    self.cells = self.cells[1:] + [[" "] * self.cols]
                    self.y -= 1
            elif c == "\b":
                self.x = max(self.x - 1, 0)
            elif c >= " ":
                if self.x < self.cols:
                    self.cells[self.y][self.x] = c
                self.x += 1

    def control(self, private, args, kind):
        n = [int(a or 0) for a in args.split(";")] if args else [0]
        if private:
            if private == "?" and n[0] in (1049, 47, 1047):
                self.alt = kind == "h"
                self.clear()
            return
        step = max(n[0], 1)
        if kind == "A":
            self.y = max(self.y - step, 0)
        elif kind == "B":
            self.y = min(self.y + step, self.rows - 1)
        elif kind == "C":
            self.x = min(self.x + step, self.cols - 1)
        elif kind == "D":
            self.x = max(min(self.x, self.cols) - step, 0)
        elif kind == "H":
            self.y = min(step, self.rows) - 1
            self.x = min(max(n[1] if len(n) > 1 else 1, 1), self.cols) - 1
        elif kind == "K":
            first, last = {0: (self.x, self.cols), 1: (0, self.x + 1), 2: (0, self.cols)}[n[0]]
            for x in range(first, min(last, self.cols)):
                self.cells[self.y][x] = " "
        elif kind == "J":
            if n[0] == 2:
                self.cells = [[" "] * self.cols for _ in range(self.rows)]
            else:
                self.control("", "", "K")
                for y in range(self.y + 1, self.rows):
                    self.cells[y] = [" "] * self.cols
        elif kind not in "mhlrnq":
            raise Failed(f"unknown sequence CSI {args}{kind}")

    def wait(self, *texts, gone=(), timeout=20):
        """Waits until the screen shows all of texts and none of gone."""
        end = time.monotonic() + timeout
        while True:
            while self.pump(0.05):
                pass
            s = self.screen()
            if all(t in s for t in texts) and not any(t in s for t in gone):
                return s
            if time.monotonic() > end:
                raise Failed(f"no {[t for t in texts if t not in s] or gone!r} in {timeout} s on the screen:\n{s}")

    def key(self, *names):
        for n in names:
            # Longer than the pause in which the program ignores Enter held
            # since the previous page.
            time.sleep(0.4 if n == "enter" else 0.1)
            os.write(self.fd, KEYS.get(n, n).encode())

    def type(self, text):
        time.sleep(0.1)
        os.write(self.fd, text.encode())

    def settle(self, quiet=0.5):
        while self.pump(quiet):
            pass

    def focus(self, text, limit=30):
        """Chooses the row with text: down to the end of the page, then up."""
        self.settle()
        for name in ["down"] * limit + ["up"] * limit:
            if any("> " in r and text in r.split("> ", 1)[1] for r in self.screen().split("\n")):
                return
            self.key(name)
            self.settle(0.15)
        raise Failed(f"cannot choose {text!r}:\n{self.screen()}")

    def end(self, timeout=10):
        """Waits for the program to end and returns its exit code."""
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            self.pump(0.05)
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                while self.pump(0.05):
                    pass
                self.code = os.waitstatus_to_exitcode(status)
                return self.code
        raise Failed(f"still running:\n{self.screen()}")
