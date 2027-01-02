# SPDX-License-Identifier: MPL-2.0
"""All numbers of the live wallpaper: place, movement, light and colours.

Time runs from 0 to 1 over the loop and enters only through sines and whole turns,
so the last frame runs into the first one without a seam.
"""

import math

SECONDS, FPS = 24, 30
FRAMES = SECONDS * FPS
# The film begins here: its first picture is also the still one.
FIRST = 390

# Centre of the mark as parts of the picture, moon radius as a part of its height. To the
# right and low: icons stand at the left, windows in the middle, and the clock of the lock
# screen (25…75 % across, 4…36 % down) keeps a dark ground.
PLACE = (0.80, 0.63)
RADIUS = 0.26
GROUND_Z = -2.2
WALL_Z = -1.0


def rgb(text):
    """#rrggbb to linear light."""
    c = [int(text[i : i + 2], 16) / 255 for i in (1, 3, 5)]
    return tuple(x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in c)


LOOKS = {
    # base and glow: the ground; rays: light thrown on it, per unit of the pass; key, accent, fill: the lights; smoke: what thick glass takes.
    "graphite": dict(base="#0A0A0C", glow="#1B1A21", key=(0.93, 0.96, 1.0), accent=(0.84, 0.80, 1.0),
                     fill=(0.62, 0.56, 1.0), smoke=(1.8, 1.8, 1.6), rays=(2.4, 2.2, 2.9)),
    "violet": dict(base="#0E0D13", glow="#24212E", key=(0.95, 0.94, 1.0), accent=(0.86, 0.78, 1.0),
                   fill=(0.60, 0.50, 1.0), smoke=(1.7, 1.9, 1.4), rays=(2.6, 2.1, 3.4)),
    "silver": dict(base="#08080A", glow="#1B1918", key=(1.0, 0.98, 0.95), accent=(1.0, 0.95, 0.88),
                   fill=(1.0, 0.86, 0.72), smoke=(1.7, 1.8, 2.0), rays=(2.8, 2.45, 2.1)),
}


def at(look, t):
    c, a = LOOKS[look], 2 * math.pi * t
    s, k = math.sin, math.cos
    return {
        # pitch, yaw, roll in radians
        "turn": (0.05 * s(2 * a + 0.6), 0.26 * s(a), 0.02 * s(a + 1.2)),
        "glass": {"Ior": 1.47, "Spread": 0.15, "Smoke": c["smoke"]},
        "ground": {"Base": rgb(c["base"]), "Glow": rgb(c["glow"]),
                   "GlowAt": (0.35 * s(a + 0.5) + 0.2, 0.15 * k(a) - 0.35, GROUND_Z), "GlowSize": 2.1},
        "lamp": {"At": (0.90 + 0.10 * s(a + 0.8), 0.22 + 0.08 * k(a), 0.56), "Width": 0.03, "Height": 0.10},
        # The sweep walks once around the mark per loop: a sheen on the front, a breath behind.
        "studio": {
            "Key": c["key"], "Accent": c["accent"], "Fill": c["fill"],
            "RingTurn": 0.5 * s(a + 0.9), "Ring": 1.3, "Top": 1.2, "Arc": 0.8, "Low": 1.0,
            "TopAt": (-0.66 + 0.22 * s(a + 0.4), 0.66, 0.36 + 0.15 * k(a)),
            "ArcAt": (0.83, 0.28 + 0.15 * s(a + 2.0), -0.48 + 0.10 * s(a)),
            "LowAt": (-0.80, -0.42 + 0.15 * s(a + 1.0), -0.42),
            "Beam": 2.2, "BeamTurn": -0.45 + 0.24 * s(a - 0.7),
            "Sweep": 1.2 * (0.04 + 0.96 * (0.5 + 0.5 * k(a - 4.7)) ** 2), "SweepTurn": a - 4.7, "Gain": 1.0,
        },
    }
