#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Skipped libmpv tests of pa_player (BUG-408, real-libs.yml).

`pa_player/test/*_libmpv_test.dart` skip themselves without libmpv, ffmpeg or
a stand, and a skipped test is green. This reads the report of
`flutter test --file-reporter json:<path>` and exits 1 when a test outside
ALLOWED was skipped, or when a test file of the package ran nothing.

    python3 tools/ci/libmpv_skips.py <report.json> [<test dir>]
"""

from __future__ import annotations

import json
import pathlib
import sys

TESTS = pathlib.Path(__file__).resolve().parents[2] / "clients/flutter/packages/pa_player/test"
# File -> how many of its tests may be skipped here, and why.
ALLOWED = {
    "live_libmpv_test.dart": (2, "needs the live Twitch stand (PA_TWITCH_LIVE_LAB)"),
    "netem_libmpv_test.dart": (None, "runs in netem.yml with its server"),
    "playback_matrix_libmpv_test.dart": (None, "runs in playback-matrix.yml with its cases"),
    "gapless_libmpv_test.dart": (1, "AAC in MP4: known issue in the test itself"),
}


def count(report: str) -> dict[str, list[int]]:
    """File name -> [tests that ran, tests skipped]."""
    suites: dict[int, str] = {}
    tests: dict[int, str] = {}
    out: dict[str, list[int]] = {}
    for line in report.splitlines():
        try:
            e = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(e, dict):
            continue
        kind = e.get("type")
        if kind == "suite":
            suites[e["suite"]["id"]] = pathlib.PurePosixPath(e["suite"]["path"].replace("\\", "/")).name
        elif kind == "testStart":
            tests[e["test"]["id"]] = suites[e["test"]["suiteID"]]
        elif kind == "testDone" and not e.get("hidden"):
            out.setdefault(tests[e["testID"]], [0, 0])[1 if e.get("skipped") else 0] += 1
    return out


def problems(counts: dict[str, list[int]], files: list[str]) -> list[str]:
    bad = []
    for name in files:
        ran, skipped = counts.get(name, [0, 0])
        limit = ALLOWED[name][0] if name in ALLOWED else 0
        if limit is not None and skipped > limit:
            bad.append(f"{name}: {skipped} skipped, {limit} allowed")
        elif ran == 0 and (skipped == 0 or name not in ALLOWED):
            bad.append(f"{name}: no test ran")
    return bad


def main(argv: list[str]) -> int:
    if len(argv) not in (1, 2):
        print(__doc__, file=sys.stderr)
        return 2
    files = sorted(p.name for p in pathlib.Path(argv[1] if len(argv) == 2 else TESTS).glob("*_libmpv_test.dart"))
    counts = count(pathlib.Path(argv[0]).read_text(encoding="utf-8"))
    for name in files:
        ran, skipped = counts.get(name, [0, 0])
        print(f"{name}: {ran} ran, {skipped} skipped" + (f" ({ALLOWED[name][1]})" if name in ALLOWED else ""))
    bad = problems(counts, files) if files else ["no *_libmpv_test.dart found"]
    for b in bad:
        print(f"::error::{b}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
