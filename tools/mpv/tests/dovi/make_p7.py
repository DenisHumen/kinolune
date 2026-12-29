#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Makes the Dolby Vision profile 7 clips in testdata/ from p81.hevc (PLAY-017).

    make_p7.py --hdrmeta <pa-hdrmeta> [outdir]      (default: testdata/)

The clips are what a UHD Blu-ray disc has: .m2ts with the picture on PID 0x1011
and the enhancement layer with the RPUs on PID 0x1015, no Dolby Vision
descriptor. The two shots keep their L1 brightness from p81.json.

  p7.m2ts     both layers
  p7-bl.m2ts  the picture alone, as in a studio logo before the film

p81.hevc has B-frames and a raw stream has no timestamps, so the display order
is read back from the decoder. Needs ffmpeg and ffprobe on PATH and
tools/qa/media/hdrmeta (cargo build): tools for making test data, not shipped.
"""

from __future__ import annotations

import argparse
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
RATE = 24
DELAY = 3  # frames from DTS to PTS of the first picture


def probe(path: Path, what: str) -> list[int]:
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", what, "-of", "csv=p=0", str(path)],
                         check=True, capture_output=True, text=True).stdout
    return [int(line.split(",")[0]) for line in out.split() if line.strip(",")]


def timestamps(path: Path) -> str:
    """setts for the packets of `path`: decoding order as DTS, display order as PTS."""
    shown = {pos: n for n, pos in enumerate(probe(path, "frame=pkt_pos"))}
    order = [shown[pos] for pos in probe(path, "packet=pos")]
    if sorted(order) != list(range(len(order))):
        raise SystemExit(f"{path.name}: packets and pictures do not match")
    pts = "0"
    for n, at in enumerate(order):
        pts = f"if(eq(N,{n}),{at + DELAY},{pts})"
    pts = pts.replace(",", r"\,")
    return f"setts=pts=({pts})/({RATE}*TB):dts=N/({RATE}*TB):duration=1/({RATE}*TB)"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--hdrmeta", required=True, help="path to pa-hdrmeta")
    ap.add_argument("out", nargs="?", default=str(HERE / "testdata"))
    a = ap.parse_args()
    source = HERE / "testdata" / "p81.hevc"
    out = Path(a.out)
    with tempfile.TemporaryDirectory() as d:
        bl, el = Path(d) / "bl.hevc", Path(d) / "el.hevc"
        subprocess.run([a.hdrmeta, "dovi-layers", "7-mel", str(source), str(bl), str(el)], check=True)
        # Both layers have the pictures of the source in the same order.
        setts = timestamps(source)
        for name, layers in [("p7.m2ts", [bl, el]), ("p7-bl.m2ts", [bl])]:
            cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"]
            for layer in layers:
                cmd += ["-framerate", str(RATE), "-f", "hevc", "-i", str(layer)]
            for n in range(len(layers)):
                cmd += ["-map", f"{n}:v"]
            cmd += ["-c", "copy", "-bsf:v", setts, "-fflags", "+bitexact"]
            for n, pid in zip(range(len(layers)), (0x1011, 0x1015)):
                cmd += ["-streamid", f"{n}:{pid}"]
            subprocess.run([*cmd, "-mpegts_m2ts_mode", "1", "-f", "mpegts", str(out / name)], check=True)
            print(out / name, (out / name).stat().st_size)


if __name__ == "__main__":
    main()
