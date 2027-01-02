# SPDX-License-Identifier: MPL-2.0
"""SCENE=soak of live-wallpaper-test.sh (DIST-059): does Plasma grow while the film turns? FILM (empty: the moon stands), MINUTES (30).

PLAIN=yes measures a bare player of Qt instead, with the same film and no Plasma: is it ours or not?
"""

import os
import re
import subprocess
import time
from pathlib import Path

import desk
import numpy as np
from desk import memory, ready, wallpaper

film, minutes = os.environ.get("FILM", ""), int(os.environ.get("MINUTES", 30))


def private():
    """Memory that plasmashell has for itself, in kB: what a leak shows first."""
    return int(re.search(r"^Private_Dirty:\s+(\d+)", Path(f"/proc/{desk.PLASMA}/smaps_rollup").read_text(), re.M)[1])


BARE = """import QtQuick; import QtQuick.Window; import QtMultimedia
Window { visible: true; width: 1920; height: 1080
    VideoOutput { id: out; anchors.fill: parent }
    MediaPlayer { videoOutput: out; loops: MediaPlayer.Infinite; source: "file://FILE"; Component.onCompleted: play() } }"""

ready()
time.sleep(3)
if os.environ.get("PLAIN"):
    file = next(Path("/usr/share/kinolune-os/live-wallpaper").glob(f"*{film}/1080.mp4"))
    Path("/tmp/work/bare.qml").write_text(BARE.replace("FILE", str(file)))
    desk.PLASMA = subprocess.Popen(["/usr/lib64/qt6/bin/qml", "/tmp/work/bare.qml"]).pid
else:
    for screen in range(int(os.environ.get("SCREENS", 2))):
        wallpaper(screen, WithoutCard=True, Film=film or "graphite", Moving=bool(film))
time.sleep(60)
rows = []
for _ in range(minutes):
    rows.append((time.monotonic() / 3600, private() / 1024))
    time.sleep(60)
late = rows[len(rows) // 3 :]
print(f"{film or 'still'}: {' '.join(f'{m:.0f}' for _, m in rows[:: max(1, minutes // 12)])} MB; last two thirds: {np.polyfit(*zip(*late), 1)[0]:+.1f} MB an hour, {memory()} MB in all")
