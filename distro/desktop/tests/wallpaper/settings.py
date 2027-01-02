# SPDX-License-Identifier: MPL-2.0
"""SCENE=settings of live-wallpaper-test.sh (DIST-059): a picture of the settings page, for a person to look at."""

import subprocess
import time

from desk import OUT, grab, kwin, lines, ready, wallpaper

ready()
time.sleep(2)
wallpaper(0, WithoutCard=True)
time.sleep(3)
# Right click on the desktop has no name for scripts; the page is the same as in System Settings.
subprocess.Popen(["systemsettings", "kcm_wallpaper"], stderr=open("/tmp/work/settings.log", "w"))
time.sleep(9)
kwin("workspace.windowList().filter(w => w.normalWindow).forEach(w => { w.frameGeometry = {x: 260, y: 60, width: 1400, height: 940}; })")
time.sleep(3)
grab("Virtual-0").save(OUT / "settings.png")
print("\n".join(lines()[-3:]))
