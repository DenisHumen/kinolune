#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The screen and the keyboard of a test VM over QMP (run-vm.sh, VM_SCREEN=...).

  vm_screen.py SOCKET shot FILE.png          a picture
  vm_screen.py SOCKET key meta_l+shift+t ... key presses (QEMU qcodes)
  vm_screen.py SOCKET click X Y              a click, in thousandths of the screen
  vm_screen.py SOCKET light                  mean brightness 0-255, share of lit pixels
  vm_screen.py SOCKET settle SECONDS [KEYS]  press KEYS, if given, and watch the screen: how
                                             long it is black, when it reached the picture
                                             it stays with
  vm_screen.py SOCKET film FOLDER SECONDS    pictures of the whole time (4 a second, the same
                                             ones once) and FOLDER/film.json: what was seen
                                             when (DIST-043, see kind())
  vm_screen.py SOCKET bar SECONDS            waits for the bar of the start screen, 1 if it
                                             does not come
Only the standard library. The file paths are those of the machine QEMU runs on.
"""

import json
import os
import socket
import sys
import tempfile
import time
import zlib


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
    """Size and every 7th pixel (green channel) of every 7th row. Not every 8th: the letters
    of the console are 8 by 16, and their first column and row are empty (BUG-381)."""
    path = os.path.join(folder, "frame.ppm")
    qmp("screendump", filename=path)
    with open(path, "rb") as f:
        data = f.read()
    head = data.split(b"\n", 3)
    width, height = map(int, head[1].split())
    pixels = head[3]
    rows = (pixels[y * width * 3 : (y + 1) * width * 3] for y in range(0, height, 7))
    return width, height, b"".join(row[1::21] for row in rows)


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


def kind(width: int, height: int, pixels: bytes) -> str:
    """What stands on the screen: black, splash (the moon, its bar and words, nothing else),
    or other: text of the firmware or the kernel, the session."""
    scale = 2 if min(width, height) >= 1800 else 1
    middle, high = width // 2, height * 500 // 1080
    inside = outside = 0
    for y in range(0, height, 4):
        row = pixels[y * width * 3 + 1 : (y + 1) * width * 3 : 12]  # green of every 4th pixel
        if not any(v > 40 for v in row):
            continue
        # The words below the bar may be wider than the moon.
        half = (150 if y < high + 195 * scale else 420) * scale
        across = high - 128 * scale <= y <= high + 280 * scale
        for x, v in enumerate(row):
            if v > 40:
                if across and abs(x * 4 - middle) <= half:
                    inside += 1
                else:
                    outside += 1
    if outside > 3:
        return "other"
    return "splash" if inside > 10 else "black"


def has_bar(width: int, height: int, pixels: bytes) -> bool:
    """The lower edge of the glass groove: a thin even line 240 wide at its place."""
    scale = 2 if min(width, height) >= 1800 else 1
    left, top = width // 2 - 110 * scale, height * 500 // 1080 + 172 * scale
    for y in range(top, top + 8 * scale):
        at = (y * width + left) * 3 + 1
        if all(v > 40 for v in pixels[at : at + 220 * scale * 3 : 12]):
            return True
    return False


def write_png(path: str, width: int, height: int, pixels: bytes) -> None:
    def chunk(name: bytes, data: bytes) -> bytes:
        return len(data).to_bytes(4, "big") + name + data + zlib.crc32(name + data).to_bytes(4, "big")

    rows = b"".join(b"\0" + pixels[y * width * 3 : (y + 1) * width * 3] for y in range(height))
    head = width.to_bytes(4, "big") + height.to_bytes(4, "big") + bytes([8, 2, 0, 0, 0])
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(rows, 1)) + chunk(b"IEND", b""))


def film(path: str, target: str, seconds: float, folder: str) -> None:
    os.makedirs(target, exist_ok=True)
    qmp, start, last, seen = Qmp(path), time.monotonic(), b"", []
    dump = os.path.join(folder, "frame.ppm")
    while (now := time.monotonic() - start) < seconds:
        try:
            qmp("screendump", filename=dump)
        except (ValueError, OSError):  # the machine has switched itself off
            break
        with open(dump, "rb") as f:
            head = f.read().split(b"\n", 3)
        width, height = map(int, head[1].split())
        if head[3] != last:
            last, name = head[3], f"{now:07.2f}.png"
            write_png(os.path.join(target, name), width, height, last)
            seen.append(
                {
                    "t": round(now, 2),
                    "kind": kind(width, height, last),
                    "bar": has_bar(width, height, last),
                    "size": f"{width}x{height}",
                }
            )
        time.sleep(max(0.0, 0.25 - (time.monotonic() - start - now)))
    with open(os.path.join(target, "film.json"), "w") as f:
        json.dump(seen, f)
    # Runs of the same kind, for people.
    runs: list[list] = []
    for s in seen:
        if not runs or runs[-1][1:] != [s["kind"], s["size"]]:
            runs.append([s["t"], s["kind"], s["size"]])
    print(" | ".join(f"{t:.1f} s {k} {z}" for t, k, z in runs))


def main() -> int:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    what, args = sys.argv[2], sys.argv[3:]
    if what == "film":
        with tempfile.TemporaryDirectory(dir=os.path.dirname(sys.argv[1])) as folder:
            os.chmod(folder, 0o755)
            film(sys.argv[1], args[0], float(args[1]), folder)
        return 0
    qmp = Qmp(sys.argv[1])
    with tempfile.TemporaryDirectory(dir=os.path.dirname(sys.argv[1])) as folder:
        os.chmod(folder, 0o755)
        if what == "shot":
            qmp("screendump", filename=os.path.abspath(args[0]), format="png")
        elif what == "key":
            for combination in args:
                press(qmp, combination)
                time.sleep(0.3)
        elif what == "click":
            for axis, v in zip("xy", args, strict=True):
                at = {"type": "abs", "data": {"axis": axis, "value": round(float(v) * 32.767)}}
                qmp("input-send-event", events=[at])
            for down in (True, False):
                qmp("input-send-event", events=[{"type": "btn", "data": {"button": "left", "down": down}}])
                time.sleep(0.1)
        elif what == "light":
            grid = sample(qmp, folder)[2]
            print(round(sum(grid) / len(grid), 1), round(lit(grid), 4))
        elif what == "bar":
            path, start = os.path.join(folder, "bar.ppm"), time.monotonic()
            while time.monotonic() - start < float(args[0]):
                qmp("screendump", filename=path)
                with open(path, "rb") as f:
                    head = f.read().split(b"\n", 3)
                if has_bar(*map(int, head[1].split()), head[3]):
                    return 0
                time.sleep(0.1)
            return 1
        elif what == "settle":
            settle(qmp, float(args[0]), args[1] if len(args) > 1 else None, folder)
        else:
            sys.exit(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
