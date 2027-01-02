# SPDX-License-Identifier: MPL-2.0
"""SCENE=nofilm of live-wallpaper-test.sh (DIST-059): no film in the image, or a broken one, is a still picture."""

import sys
import time
from pathlib import Path

from desk import decoders, grab, lines, ok, ready, wallpaper

ready()
time.sleep(2)
wallpaper(0, WithoutCard=True)
time.sleep(6)
image = grab("Virtual-0")
colours = len(image.getcolors(image.width * image.height))
broken = any("does not play" in line for line in lines())
films = list(Path("/usr/share/kinolune-os/live-wallpaper").glob("*/1080.mp4"))
print(colours, "colours,", len(films), "films, broken:", broken, decoders(), "open")
middle = image.crop((400, 300, 1500, 800)).getextrema()
if max(high for _, high in middle) < 8 or broken != bool(films):
    sys.exit(f"FAIL: no picture without a film {middle}")
ok("a still picture without a film")
