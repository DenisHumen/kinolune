# SPDX-License-Identifier: MPL-2.0
"""SCENE=perf of live-wallpaper-test.sh (DIST-059): what the film costs plasmashell and KWin.

WIDTH, HEIGHT and SCREENS set the screens. The numbers mean something only with a graphics
card in the container (RUN_ARGS); without one the processor draws everything.
"""

import os
import re
import subprocess
import time
from pathlib import Path

from desk import OUT, call, cpu, decoders, grab, lines, memory, ready, wallpaper

kwin = int(subprocess.run(["pgrep", "-x", "kwin_wayland"], capture_output=True, text=True).stdout.split()[0])


def report(what):
    print(f"{what:22} plasmashell {cpu(10):5.1f} %, kwin {cpu(10, kwin):5.1f} % of a core, plasmashell {memory()} MB, {decoders()} open")


ready()
time.sleep(5)
info = call("org.kde.KWin", "/KWin", "org.kde.KWin", "supportInformation").unpack()[0]
print("\n".join(re.findall(r"^(?:OpenGL renderer string|Compositing Type|Geometry|Scale).*", info, re.M)))
screens = int(os.environ.get("SCREENS", 2))
for i in range(screens):
    wallpaper(i, Moving=False, WithoutCard=True)
time.sleep(4)
report("still")
for i in range(screens):
    wallpaper(i, Moving=True, WithoutCard=True)
time.sleep(5)
report("moving")
grab().save(OUT / "perf.png")
for i in range(screens):
    wallpaper(i, Moving=False, WithoutCard=True)
time.sleep(4)
report("still again")
log = Path("/tmp/work/plasma.log").read_text(errors="replace")
print("\n".join(sorted(set(re.findall(r"(?:HW|hw|accel|codec).*", log)))[:12]))
print("\n".join(lines()[-4:]))
