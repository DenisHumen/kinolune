# SPDX-License-Identifier: MPL-2.0
"""SCENE=large of live-wallpaper-test.sh (DIST-059): the 4K film is broken, so the small one plays.

For a screen of 4K (WIDTH=3840 HEIGHT=2160 SCREENS=1) and a card that decodes AV1 (AV1=yes pretends).
"""

import sys
import time

from desk import decoders, lines, ok, ready, wait, wallpaper

ready()
time.sleep(3)
for name, sizes in (("graphite", ("2160",)), ("badbig", ("2160", "1080")), ("nobig", ("2160", "1080"))):
    at = len(lines())
    wallpaper(0, WithoutCard=True, Film=name, Moving=True)
    for size in sizes:
        at = wait(f"^open [0-9]+-{name}@100 {size}", 15, at)
    wait("^play", 15, at)
    time.sleep(3)
    if decoders() != 1:
        sys.exit(f"FAIL: {name}: {decoders()} films open")
    ok(f"{name}: plays from {sizes[-1]}.mp4")
