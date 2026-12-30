#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Colour bars in Dolby Vision profile 5, to see the colours (PLAY-DSK-003).

    make_bars.py out.mp4 [seconds]

White, yellow, cyan, green, magenta, red, blue and black of BT.709 at 203 nits,
as the profile stores them: IPT in PQ, full range, no other layer. A renderer
that knows the profile shows the bars; any other shows red as purple and green
as orange. The metadata of every picture is the first of testdata/p5.hevc, and
the profile stands in a dvcC box, which FFmpeg cannot write for a raw stream.

Needs numpy, and ffmpeg with libx265: tools for making test data, not shipped.
"""

import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
WIDTH, HEIGHT, RATE = 1280, 720, 24
NITS = 203
BARS = [(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1), (0, 0, 0)]

BT709_TO_2020 = np.array([[0.6274, 0.3293, 0.0433], [0.0691, 0.9195, 0.0114], [0.0164, 0.0880, 0.8956]])
# What the decoder does (metadata of testdata/p5.json), undone here.
YCC_TO_LMS = np.array([[8192, 799, 1681], [8192, -933, 1091], [8192, 267, -5545]]) / 8192
LMS_MIX = np.array([[17081, -349, -349], [-349, 17081, -349], [-349, -349, 17081]]) / 16384
LMS_TO_2020 = np.array([[3.06441879, -2.16597676, 0.10155818],
                        [-0.65612108, 1.78554118, -0.12943749],
                        [0.01736321, -0.04725154, 1.03004253]])


def pq(nits: np.ndarray) -> np.ndarray:
    y = np.power(np.clip(nits, 0, None) / 10000, 2610 / 16384)
    return np.power((3424 / 4096 + 2413 / 128 * y) / (1 + 2392 / 128 * y), 2523 / 32)


def picture() -> bytes:
    codes = []
    for bar in BARS:
        rgb = BT709_TO_2020 @ np.array(bar, float) * NITS
        lms = np.linalg.inv(LMS_TO_2020 @ LMS_MIX) @ rgb
        ipt = np.linalg.inv(YCC_TO_LMS) @ pq(lms) + np.array([0, 0.5, 0.5])
        codes.append(np.clip(np.round(ipt * 1023), 0, 1023).astype("<u2"))
    planes = []
    for n, (w, h) in enumerate([(WIDTH, HEIGHT), (WIDTH // 2, HEIGHT // 2), (WIDTH // 2, HEIGHT // 2)]):
        row = np.array([codes[x * len(BARS) // w][n] for x in range(w)], "<u2")
        planes.append(np.tile(row, (h, 1)).tobytes())
    return b"".join(planes)


def units(stream: bytes) -> list[bytes]:
    parts = stream.replace(b"\0\0\0\1", b"\0\0\1").split(b"\0\0\1")
    return [p.rstrip(b"\0") for p in parts[1:]]


def kind(unit: bytes) -> int:
    return unit[0] >> 1 & 63


def with_metadata(stream: bytes, rpu: bytes) -> bytes:
    out, open_picture = b"", False
    for u in units(stream):
        if open_picture and (kind(u) >= 32 or u[2] & 0x80):
            out += b"\0\0\0\1" + rpu
            open_picture = False
        out += b"\0\0\0\1" + u
        open_picture = open_picture or kind(u) < 32
    return out + b"\0\0\0\1" + rpu


def with_profile(mp4: bytes) -> bytes:
    """A dvcC box in the sample entry. The index lies after the pictures, so
    their offsets stay."""
    # Version 1.0, profile 5, level 5, RPU and base layer, nothing compatible.
    record = bytes([1, 0, 5 << 1, 5 << 3 | 0b101]) + bytes(20)
    box = struct.pack(">I4s", 8 + len(record), b"dvcC") + record
    data = bytearray(mp4)
    at, path = 0, [b"moov", b"trak", b"mdia", b"minf", b"stbl", b"stsd", b"hev1"]
    for name in path:
        while data[at + 4:at + 8] != name:
            at += struct.unpack_from(">I", data, at)[0]
        size = struct.unpack_from(">I", data, at)[0]
        struct.pack_into(">I", data, at, size + len(box))
        end = at + size
        at += 16 if name == b"stsd" else 8
    data[end:end] = box
    return bytes(data)


def main() -> None:
    out, seconds = Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 10
    rpu = next(u for u in units((HERE / "testdata/p5.hevc").read_bytes()) if kind(u) == 62)
    ffmpeg = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"]
    with tempfile.TemporaryDirectory() as d:
        raw, bars, mp4 = Path(d) / "raw.hevc", Path(d) / "bars.hevc", Path(d) / "bars.mp4"
        subprocess.run(
            [*ffmpeg, "-f", "rawvideo", "-pix_fmt", "yuv420p10le", "-s", f"{WIDTH}x{HEIGHT}", "-r", str(RATE),
             "-i", "-", "-c:v", "libx265", "-preset", "ultrafast", "-crf", "12",
             "-x265-params", "log-level=error:bframes=0:keyint=24:repeat-headers=1:aud=1:range=full", str(raw)],
            input=picture() * (RATE * seconds), check=True)
        bars.write_bytes(with_metadata(raw.read_bytes(), rpu))
        subprocess.run([*ffmpeg, "-framerate", str(RATE), "-i", str(bars), "-c", "copy", "-tag:v", "hev1",
                        str(mp4)], check=True)
        out.write_bytes(with_profile(mp4.read_bytes()))


if __name__ == "__main__":
    main()
