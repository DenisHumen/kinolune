#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The clips of the demo library (PKG-013, ADR-NNNN).

The demo of a store build plays real, freely licensed video, so a reviewer of
the App Store needs no source of their own. The clips are listed in
clients/flutter/app/assets/demo-clips/clips.json, shared by the Flutter apps
and the Apple TV app. The video itself is never committed: it is made before
a store build.

    python3 tools/demo/clips.py check [--require]
        checks the list, the pictures and the clips that are there (size,
        total limit); --require fails when a clip is missing (store builds).
    python3 tools/demo/clips.py fetch [--cache DIR]
        downloads each source from its official address, compares size and
        SHA-256, and encodes a small H.264/AAC MP4 with ffmpeg. Clips that
        are there already are kept; delete a file to make it again.
    python3 tools/demo/clips.py clean
        removes the clips: a build without them has the demo of pictures.

Standard library only (Python >= 3.10). `fetch` needs ffmpeg and a network.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CLIPS = ROOT / "clients/flutter/app/assets/demo-clips"
PICTURES = ROOT / "clients/flutter/app/assets/demo-films"
#: Licences that allow a shortened, re-encoded copy inside the app.
LICENCES = {"CC-BY-3.0", "CC-BY-4.0", "CC0-1.0"}
TEXTS = ("id", "file", "title", "overview", "director", "poster", "backdrop", "licence", "attribution")
AUDIO_KBPS = 96
HEIGHT = 540
USER_AGENT = "kinolune-demo-clips/1"
#: Seconds between the tries to download a source.
PAUSES = (10, 30, 60, 120)


class ClipError(Exception):
    pass


def load(folder: Path = CLIPS) -> dict:
    return json.loads((folder / "clips.json").read_text(encoding="utf-8"))


def problems(manifest: dict, folder: Path, pictures: Path, require: bool = False) -> list[str]:
    """What is wrong with the list or with the clips on disk."""
    found = []
    limit = manifest.get("max_total_bytes")
    if not isinstance(limit, int) or limit <= 0:
        return ["max_total_bytes is missing"]
    clips = manifest.get("clips") or []
    if not clips:
        found.append("no clips")
    ids: set[str] = set()
    total = 0
    for clip in clips:
        name = clip.get("id", "?")
        missing = [k for k in TEXTS if not isinstance(clip.get(k), str) or not clip[k].strip()]
        if missing:
            found.append(f"{name}: no {', '.join(missing)}")
            continue
        if name in ids:
            found.append(f"{name}: the id is used twice")
        ids.add(name)
        if not re.fullmatch(r"[a-z0-9-]+\.mp4", clip["file"]):
            found.append(f"{name}: the file must be a plain .mp4 name")
            continue
        if clip["licence"] not in LICENCES:
            found.append(f"{name}: the licence {clip['licence']} is not allowed")
        if not isinstance(clip.get("seconds"), int) or clip["seconds"] <= 0:
            found.append(f"{name}: no length")
        if not isinstance(clip.get("year"), int):
            found.append(f"{name}: no year")
        for key in ("poster", "backdrop"):
            if not (pictures / clip[key]).is_file():
                found.append(f"{name}: no picture {clip[key]}")
        source = clip.get("source") or {}
        if not str(source.get("url", "")).startswith("https://"):
            found.append(f"{name}: the source must be https")
        if not re.fullmatch(r"[0-9a-f]{64}", str(source.get("sha256", ""))):
            found.append(f"{name}: the source has no sha256")
        if not isinstance(source.get("size"), int):
            found.append(f"{name}: the source has no size")
        path = folder / clip["file"]
        if path.is_file():
            total += path.stat().st_size
        elif require:
            found.append(f"{name}: {clip['file']} is not there, run tools/demo/clips.py fetch")
    if total > limit:
        found.append(f"the clips take {total} bytes, the limit is {limit}")
    return found


def video_kbps(limit: int, seconds: int) -> int:
    """The video bit rate that keeps `seconds` below `limit` bytes, with 8 %
    left for the container and the encoder's overshoot."""
    kbps = int(limit * 8 * 0.92 / seconds / 1000) - AUDIO_KBPS
    if kbps < 150:
        raise ClipError(f"{seconds} s do not fit into {limit} bytes")
    return min(kbps, 1500)


def ffmpeg_command(ffmpeg: str, source: Path, out: Path, kbps: int) -> list[str]:
    return [
        ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
        "-i", str(source),
        "-map", "0:v:0", "-map", "0:a:0?", "-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1",
        "-vf", f"scale=-2:{HEIGHT}",
        "-c:v", "libx264", "-preset", "slow", "-profile:v", "high", "-pix_fmt", "yuv420p",
        "-b:v", f"{kbps}k", "-maxrate", f"{kbps * 3 // 2}k", "-bufsize", f"{kbps * 2}k",
        "-c:a", "aac", "-b:a", f"{AUDIO_KBPS}k", "-ac", "2",
        "-movflags", "+faststart", "-f", "mp4", str(out),
    ]  # fmt: skip


def verify(path: Path, source: dict) -> None:
    size = path.stat().st_size
    if size != source["size"]:
        raise ClipError(f"{source['url']}: {size} bytes instead of {source['size']}")
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != source["sha256"]:
        raise ClipError(f"{source['url']}: wrong SHA-256 {digest}")


def download(source: dict, dest: Path) -> None:
    """The site refuses a build machine now and then: it is asked again."""
    for pause in (*PAUSES, None):
        request = urllib.request.Request(source["url"], headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(request, timeout=60) as response, dest.open("wb") as out:
                shutil.copyfileobj(response, out, 1 << 20)
            break
        except OSError as error:
            if pause is None:
                raise
            print(f"{error}, again in {pause} s", flush=True)
            time.sleep(pause)
    verify(dest, source)


def fetch(manifest: dict, folder: Path, cache: Path | None) -> None:
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        raise ClipError("ffmpeg is not installed")
    # Every clip gets its share of the limit by its length.
    seconds = sum(c["seconds"] for c in manifest["clips"])
    kbps = video_kbps(manifest["max_total_bytes"], seconds)
    with tempfile.TemporaryDirectory() as tmp:
        store = cache or Path(tmp)
        store.mkdir(parents=True, exist_ok=True)
        for clip in manifest["clips"]:
            out = folder / clip["file"]
            if out.is_file():
                print(f"keep {out.name}")
                continue
            original = store / f"{clip['source']['sha256']}.src"
            if not original.is_file():
                print(f"get  {clip['source']['url']}")
                part = original.with_suffix(".part")
                download(clip["source"], part)
                part.replace(original)
            verify(original, clip["source"])
            made = Path(tmp) / clip["file"]
            subprocess.run(ffmpeg_command(ffmpeg, original, made, kbps), check=True)
            shutil.move(made, out)
            print(f"made {out.name}, {out.stat().st_size / 1e6:.1f} MB")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check").add_argument("--require", action="store_true")
    sub.add_parser("fetch").add_argument("--cache", type=Path, help="keeps the downloaded sources here")
    sub.add_parser("clean")
    args = parser.parse_args(argv)
    manifest = load()
    if args.command == "clean":
        for clip in manifest["clips"]:
            (CLIPS / clip["file"]).unlink(missing_ok=True)
        return 0
    wrong = problems(manifest, CLIPS, PICTURES)
    if not wrong and args.command == "fetch":
        try:
            fetch(manifest, CLIPS, args.cache)
        except (ClipError, OSError, subprocess.CalledProcessError) as error:
            print(f"clips.py: {error}", file=sys.stderr)
            return 1
    require = args.command == "fetch" or args.require
    wrong = problems(manifest, CLIPS, PICTURES, require)
    for line in wrong:
        print(line, file=sys.stderr)
    if not wrong:
        print("demo clips: ok")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
