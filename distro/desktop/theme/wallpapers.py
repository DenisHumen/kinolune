# SPDX-License-Identifier: MPL-2.0
"""Wallpapers of Kinolune OS, drawn from a few numbers (В19 and В20 of os-v3).

"Kinolune" is the plain one and the default; "Серп" and "Затмение" are there to
choose. The dark ones also stand behind the login and the lock screen, so the
places of the text there are checked: nothing brighter than #2a2a2d.
"""

import json
import math
import sys

from svg import n, svg

W, H = 3840, 2160
LIMIT = 0x2A

# What is written right on the picture, as parts of the screen: the clock and the
# date. The name, the password and the buttons have a plate of their own.
TEXT_ZONES = ((0.25, 0.04, 0.75, 0.36),)


class Disc:
    """A field, a bright disc and a dark one that leaves a crescent of it."""

    def __init__(self, field: str, disc: str, edge: tuple[str, str], bright, dark) -> None:
        self.field, self.disc, self.edge, self.bright, self.dark = field, disc, edge, bright, dark

    def draw(self) -> str:
        bx, by, br = self.bright
        dx, dy, dr = self.dark
        body = (
            f'<defs><linearGradient id="e" gradientUnits="userSpaceOnUse" x1="{n(bx - br * 0.6)}" y1="{n(by - br)}" '
            f'x2="{n(bx + br * 0.9)}" y2="{n(by)}"><stop offset="0" stop-color="{self.edge[0]}"/>'
            f'<stop offset="1" stop-color="{self.edge[1]}"/></linearGradient></defs>'
            f'<rect width="{W}" height="{H}" fill="{self.field}"/>'
            f'<circle cx="{n(bx)}" cy="{n(by)}" r="{n(br)}" fill="url(#e)"/>'
            f'<circle cx="{n(dx)}" cy="{n(dy)}" r="{n(dr)}" fill="{self.disc}"/>'
        )
        return svg(W, H, body)

    def check(self, name: str) -> None:
        for x0, y0, x1, y1 in TEXT_ZONES:
            for i in range(41):
                for j in range(41):
                    x, y = W * (x0 + (x1 - x0) * i / 40), H * (y0 + (y1 - y0) * j / 40)
                    if math.hypot(x - self.dark[0], y - self.dark[1]) <= self.dark[2]:
                        colour = self.disc
                    elif math.hypot(x - self.bright[0], y - self.bright[1]) <= self.bright[2]:
                        colour = self.edge[0]
                    else:
                        colour = self.field
                    if max(int(colour[k : k + 2], 16) for k in (1, 3, 5)) > LIMIT:
                        sys.exit(f"wallpaper {name}: too bright behind the text at {x:.0f},{y:.0f}")


def plain(top: str, bottom: str) -> str:
    return svg(
        W,
        H,
        f'<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{top}"/>'
        f'<stop offset="1" stop-color="{bottom}"/></linearGradient></defs><rect width="{W}" height="{H}" fill="url(#g)"/>',
    )


def metadata(ident: str, names: dict[str, str]) -> str:
    data = {
        "KPlugin": {
            "Authors": [{"Name": "Kinolune project"}],
            "Id": ident,
            "License": "MPL-2.0",
            "Name": names["en"],
            "Name[ru]": names["ru"],
            "Name[uk]": names["uk"],
        }
    }
    return json.dumps(data, ensure_ascii=False, indent=4) + "\n"


def files(dark: dict[str, str], light: dict[str, str]) -> dict[str, str]:
    # Plasma takes images_dark for a dark colour scheme and images for a light one.
    crescent = (3060, 2990, 1800), (3086, 3030, 1800)
    eclipse = (1920, 2560, 1010), (1920, 2588, 1014)
    drawn = {
        "KinoluneCrescent": (
            {"en": "Crescent", "ru": "Серп", "uk": "Серп"},
            Disc("#0a0a0c", "#111113", ("#96969c", "#141417"), *crescent),
            Disc("#e9e9ed", "#dfdfe4", ("#a9a9b0", "#e3e3e8"), *crescent),
        ),
        "KinoluneEclipse": (
            {"en": "Eclipse", "ru": "Затмение", "uk": "Затемнення"},
            Disc("#0a0a0c", "#060608", ("#c7c7cc", "#2a2a2d"), *eclipse),
            Disc("#e9e9ed", "#dfdfe4", ("#8f8f96", "#d4d4da"), *eclipse),
        ),
    }
    out = {}
    image = f"{W}x{H}.svg"
    base = "wallpapers/Kinolune/"
    out[base + "metadata.json"] = metadata("Kinolune", {"en": "Onyx", "ru": "Оникс", "uk": "Онікс"})
    out[base + f"contents/images_dark/{image}"] = plain("#101012", dark["bg-base"])
    out[base + f"contents/images/{image}"] = plain("#ececf0", "#e2e2e7")
    for ident, (names, night, day) in drawn.items():
        night.check(ident)
        base = f"wallpapers/{ident}/"
        out[base + "metadata.json"] = metadata(ident, names)
        out[base + f"contents/images_dark/{image}"] = night.draw()
        out[base + f"contents/images/{image}"] = day.draw()
    return out
