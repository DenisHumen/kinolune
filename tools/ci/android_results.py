#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""CI-006: reads the JUnit files of `connectedDebugAndroidTest`.

A test whose assumption does not hold is skipped, and Gradle stays green: a test
APK without libmpv would skip every subtitle test. So a skipped test fails the
run unless its class is in MAY_SKIP, and so does a run without tests.

    android_results.py <build/outputs/androidTest-results>
"""

from __future__ import annotations

import sys
import xml.etree.ElementTree as ET
from pathlib import Path

# Class -> why it may be skipped.
MAY_SKIP = {
    "AppCoreTest": "runs alone, with the core of the app in the APK",
    "PlaybackMatrixTest": "started by tools/qa/playback/android.sh",
    "SambaStreamingTest": "needs a Samba server",
    "UnsupportedVideoTest": "the device may decode MPEG-2",
}


def check(root: Path) -> tuple[list[str], list[str]]:
    """Returns the lines to print and the problems."""
    lines: list[str] = []
    problems: list[str] = []
    passed = 0
    for path in sorted(root.rglob("TEST-*.xml")):
        for case in ET.parse(path).getroot().iter("testcase"):
            cls = case.get("classname", "").rsplit(".", 1)[-1]
            name = f"{cls}.{case.get('name', '')}"
            if case.find("failure") is not None or case.find("error") is not None:
                problems.append(f"failed: {name}")
            elif case.find("skipped") is not None:
                if cls in MAY_SKIP:
                    lines.append(f"skipped: {name} ({MAY_SKIP[cls]})")
                else:
                    problems.append(f"skipped without a reason: {name}")
            else:
                passed += 1
    if not passed:
        problems.append(f"no test passed in {root}")
    lines.append(f"passed: {passed}")
    return lines, problems


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    lines, problems = check(Path(sys.argv[1]))
    print("\n".join(lines))
    for p in problems:
        print(f"::error::{p}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
