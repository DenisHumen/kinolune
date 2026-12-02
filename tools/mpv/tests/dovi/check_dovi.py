#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Dolby Vision metadata through libdovi in our libmpv (PLAY-014).

Plays the profile 5 and 8.1 samples from make_samples.sh in libmpv (ctypes,
vo=null: no GPU or display) and watches video-params/max-pq-y and
video-params/avg-pq-y: the per-scene brightness (L1) that libplacebo's tone
mapping uses. mpv takes it from FFmpeg's AVDOVIMetadata and, with libdovi in
libplacebo (PLAY-014), again from the raw RPU (pl_hdr_metadata_from_dovi_rpu).
Each sample has two shots with different L1 values: both must show up, in
order, with the exact values from testdata/p5.json and p81.json. libdovi
itself is checked at build time by tools/mpv/check_libdovi.c.

    check_dovi.py --lib out/linux-x86_64/lib/libmpv.so.2 [--media DIR]

Pure stdlib (Python 3.9+).
"""

from __future__ import annotations

import argparse
import ctypes as C
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SAMPLES = ["p5", "p81"]

OPTIONS = {
    "vo": "null",
    "ao": "null",
    "config": "no",
    "terminal": "no",
    "msg-level": "all=error",
    "hwdec": "no",
    "idle": "yes",
    "vd-lavc-threads": "1",
}

MPV_FORMAT_STRING = 1
MPV_EVENT_NONE = 0
MPV_EVENT_SHUTDOWN = 1
MPV_EVENT_END_FILE = 7
MPV_EVENT_PROPERTY_CHANGE = 22


class EventProperty(C.Structure):
    _fields_ = [("name", C.c_char_p), ("format", C.c_int), ("data", C.c_void_p)]


class Event(C.Structure):
    _fields_ = [
        ("event_id", C.c_int),
        ("error", C.c_int),
        ("reply_userdata", C.c_uint64),
        ("data", C.c_void_p),
    ]


def load(lib: str):
    m = C.CDLL(lib)
    m.mpv_create.restype = C.c_void_p
    m.mpv_initialize.argtypes = [C.c_void_p]
    m.mpv_set_option_string.argtypes = [C.c_void_p, C.c_char_p, C.c_char_p]
    m.mpv_observe_property.argtypes = [C.c_void_p, C.c_uint64, C.c_char_p, C.c_int]
    m.mpv_command.argtypes = [C.c_void_p, C.POINTER(C.c_char_p)]
    m.mpv_wait_event.argtypes = [C.c_void_p, C.c_double]
    m.mpv_wait_event.restype = C.POINTER(Event)
    m.mpv_terminate_destroy.argtypes = [C.c_void_p]
    return m


def expected(sample: str) -> list[tuple[float, float]]:
    cfg = json.loads((HERE / "testdata" / f"{sample}.json").read_text())
    out = []
    for shot in cfg["shots"]:
        for block in shot["metadata_blocks"]:
            l1 = block.get("Level1")
            if l1:
                out.append((l1["max_pq"] / 4095.0, l1["avg_pq"] / 4095.0))
    return out


def play(m, path: Path) -> list[tuple[float, float]]:
    """(max-pq-y, avg-pq-y) of each frame where they change, in play order."""
    h = m.mpv_create()
    for k, v in OPTIONS.items():
        if m.mpv_set_option_string(h, k.encode(), v.encode()) < 0:
            raise SystemExit(f"mpv option {k}={v} rejected")
    if m.mpv_initialize(h) < 0:
        raise SystemExit("mpv_initialize failed")
    m.mpv_observe_property(h, 1, b"video-params/max-pq-y", MPV_FORMAT_STRING)
    m.mpv_observe_property(h, 2, b"video-params/avg-pq-y", MPV_FORMAT_STRING)
    args = (C.c_char_p * 3)(b"loadfile", str(path).encode(), None)
    m.mpv_command(h, args)
    cur = [None, None]
    seen: list[tuple[float, float]] = []
    loaded = False
    try:
        while True:
            ev = m.mpv_wait_event(h, 10.0).contents
            if ev.event_id == MPV_EVENT_NONE:
                raise SystemExit(f"{path.name}: timeout")
            if ev.event_id == MPV_EVENT_SHUTDOWN:
                break
            if ev.event_id == MPV_EVENT_END_FILE:
                if loaded or seen:
                    break
                loaded = True
                continue
            if ev.event_id != MPV_EVENT_PROPERTY_CHANGE:
                continue
            prop = C.cast(ev.data, C.POINTER(EventProperty)).contents
            val = None
            if prop.format == MPV_FORMAT_STRING and prop.data:
                val = float(C.cast(prop.data, C.POINTER(C.c_char_p)).contents.value)
            cur[ev.reply_userdata - 1] = val
            if None not in cur:
                pair = (cur[0], cur[1])
                if not seen or seen[-1] != pair:
                    seen.append(pair)
    finally:
        m.mpv_terminate_destroy(h)
    return seen


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--lib", required=True, help="path to libmpv")
    ap.add_argument("--media", default=str(HERE / "testdata"), help="directory with p5.hevc and p81.hevc")
    a = ap.parse_args()
    m = load(a.lib)
    fail = 0
    for sample in SAMPLES:
        want = expected(sample)
        got = play(m, Path(a.media) / f"{sample}.hevc")
        # Property updates may be coalesced, never invented: the L1 pairs of
        # the shots must appear in order (an intermediate mixed pair, when
        # max and avg change in separate events, is ignored).
        it = iter(got)
        ok = all(any(abs(g[0] - w[0]) < 1e-3 and abs(g[1] - w[1]) < 1e-3 for g in it) for w in want)
        fmt = lambda xs: ", ".join(f"({x:.4f}, {y:.4f})" for x, y in xs)  # noqa: E731
        if ok:
            print(f"ok: {sample}: L1 per shot (max-pq-y, avg-pq-y) = {fmt(want)}")
        else:
            print(f"FAIL: {sample}: expected {fmt(want)}, libmpv reported [{fmt(got)}]")
            fail = 1
    return fail


if __name__ == "__main__":
    sys.exit(main())
