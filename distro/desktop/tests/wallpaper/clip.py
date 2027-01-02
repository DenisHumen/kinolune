# SPDX-License-Identifier: MPL-2.0
"""A seamless test film for the live wallpaper (DIST-059): a dark glass disc that sways, light over it.

    python3 clip.py WIDTH HEIGHT FPS SECONDS | ffmpeg -f rawvideo -pix_fmt yuv420p10le -s WxH -r FPS -i - ...

Every movement is a whole number of turns, so the picture after the last one is the first.
A little noise, the same in every loop, stands for the grain of a rendered film.
"""

import sys

import numpy as np

w, h, fps, seconds = (int(v) for v in sys.argv[1:5])
total = fps * seconds
y, x = np.mgrid[0:h, 0:w].astype(np.float32)
x, y = (x - w / 2) / h, (y - h / 2) / h
grain = np.random.default_rng(1).normal(0, 1.2, (8, h, w)).astype(np.float32)
for i in range(total):
    t = 2 * np.pi * i / total
    cx = 0.05 * np.sin(t)
    r = np.hypot(x - cx, y)
    disc = np.clip((0.32 - r) * h / 2, 0, 1)
    cut = np.clip((np.hypot(x - cx - 0.1, y + 0.04) - 0.27) * h / 2, 0, 1)
    shine = np.exp(-(((x - cx) * np.cos(0.6) + y * np.sin(0.6) - 0.3 * np.sin(t)) ** 2) / 0.006)
    rim = np.exp(-((r - 0.315) ** 2) / 0.00006)
    halo = np.exp(-(r**2) / 0.25)
    luma = 90 + 50 * halo + disc * cut * (60 + 330 * shine) + 260 * rim * (0.5 + 0.5 * np.sin(np.arctan2(y, x - cx) + t))
    luma = np.clip(luma + grain[i % 8], 64, 940).astype("<u2")
    violet = 10 * halo + 24 * disc * shine
    u = np.clip(512 + violet[::2, ::2], 64, 960).astype("<u2")
    v = np.clip(512 + 0.6 * violet[::2, ::2], 64, 960).astype("<u2")
    for plane in (luma, u, v):
        sys.stdout.buffer.write(plane.tobytes())
