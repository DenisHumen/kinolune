#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The screen and the keyboard of a test VM over QMP (run-vm.sh, VM_SCREEN=...).

  vm_screen.py SOCKET shot FILE.png          a picture
  vm_screen.py SOCKET key meta_l+shift+t ... key presses (QEMU qcodes)
  vm_screen.py SOCKET light                  mean brightness 0-255, share of lit pixels
  vm_screen.py SOCKET settle SECONDS [KEYS]  press KEYS, if given, and watch the screen: how
                                             long it is black, when it reached the picture
                                             it stays with
Only the standard library. The file paths are those of the machine QEMU runs on.
"""

import json
import os
import socket
import sys
import tempfile
import time


class Qmp:
    def __init__(self, path: str) -> None:
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.file = self.sock.makefile("rw")
        self.file.readline()
        self("qmp_capabilities")

    def __call__(self, command: str, **arguments: object) -> object:
        self.file.write(json.dumps({"execute": command, "arguments": arguments}) + "\n")
        self.file.flush()
        while True:
            reply = json.loads(self.file.readline())
            if "error" in reply:
                sys.exit(f"{command}: {reply['error']['desc']}")
            if "return" in reply:
                return reply["return"]


def sample(qmp: Qmp, folder: str) -> tuple[int, int, bytes]:
    """Size and every 8th pixel (green channel) of every 8th row."""
    path = os.path.join(folder, "frame.ppm")
    qmp("screendump", filename=path)
    with open(path, "rb") as f:
        data = f.read()
    head = data.split(b"\n", 3)
    width, height = map(int, head[1].split())
    pixels = head[3]
    rows = (pixels[y * width * 3 : (y + 1) * width * 3] for y in range(0, height, 8))
    return width, height, b"".join(row[1::24] for row in rows)


def lit(grid: bytes) -> float:
    return sum(v > 24 for v in grid) / len(grid)


def distance(a: tuple[int, int, bytes], b: tuple[int, int, bytes]) -> float:
    """Share of sampled pixels that differ visibly."""
    if a[:2] != b[:2]:
        return 1.0
    return sum(abs(x - y) > 24 for x, y in zip(a[2], b[2], strict=True)) / len(a[2])


def press(qmp: Qmp, combination: str) -> None:
    qmp("send-key", keys=[{"type": "qcode", "data": k} for k in combination.split("+")])


def settle(qmp: Qmp, seconds: float, keys: str | None, folder: str) -> None:
    start = time.monotonic()
    if keys:
        press(qmp, keys)
    frames = []
    while (now := time.monotonic() - start) < seconds:
        frames.append((now, sample(qmp, folder)))
        time.sleep(max(0.0, 0.25 - (time.monotonic() - start - now)))
    last = frames[-1][1]
    dark = [t for t, f in frames if lit(f[2]) < 0.001]
    # Black counts as "not there yet" by itself: two dark pictures differ little.
    changed = [t for t, f in frames if distance(f, last) > 0.01 or (t in dark and lit(last[2]) >= 0.001)]
    after = [t for t, f in frames if not changed or t > changed[-1]]
    print(
        json.dumps(
            {
                "settled_s": round(after[0], 1) if after else None,
                "black_s": round(0.25 * len(dark), 1),
                "last_black_s": round(dark[-1], 1) if dark else None,
                "end_lit": round(lit(last[2]), 4),
            }
        )
    )


def main() -> int:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    qmp, what, args = Qmp(sys.argv[1]), sys.argv[2], sys.argv[3:]
    with tempfile.TemporaryDirectory(dir=os.path.dirname(sys.argv[1])) as folder:
        os.chmod(folder, 0o755)
        if what == "shot":
            qmp("screendump", filename=os.path.abspath(args[0]), format="png")
        elif what == "key":
            for combination in args:
                press(qmp, combination)
                time.sleep(0.3)
        elif what == "light":
            grid = sample(qmp, folder)[2]
            print(round(sum(grid) / len(grid), 1), round(lit(grid), 4))
        elif what == "settle":
            settle(qmp, float(args[0]), args[1] if len(args) > 1 else None, folder)
        else:
            sys.exit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
