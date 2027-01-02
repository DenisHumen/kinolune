# SPDX-License-Identifier: MPL-2.0
"""The Plasma style: panel, popups, tooltips, task buttons and list rows.

Everything that is not here comes from the stock style of Plasma, which takes
the colours of our scheme. Colours are classes of the colour scheme, so the one
style serves the dark and the light desktop.
"""

import math

from svg import n, svg

CLASSES = ("Text", "Background", "Highlight", "NeutralText", "ViewBackground", "ButtonBackground")
# For a program that shows the file without a colour scheme.
STYLE = '<style type="text/css" id="current-color-scheme">' + "".join(
    f".ColorScheme-{name}{{color:{value}}}"
    for name, value in zip(CLASSES, ("#f4f4f5", "#141416", "#66666c", "#d9b36a", "#08080a", "#1f1f21"))
) + "</style>"


class Sheet:
    """Collects the pieces of one SVG; every piece lies in its own place."""

    def __init__(self) -> None:
        self.parts: list[str] = []
        self.y = 0.0

    def row(self, height: float) -> float:
        y = self.y
        self.y += height + 4
        return y

    def hint(self, name: str, width: float = 1, height: float = 1) -> None:
        y = self.row(height)
        self.parts.append(f'<rect id="{name}" x="120" y="{n(y)}" width="{n(width)}" height="{n(height)}" fill="#f0f"/>')

    def margins(self, prefix: str, top: float, side: float, bottom: float | None = None) -> None:
        bottom = top if bottom is None else bottom
        for name, w, h in (("top", 1, top), ("bottom", 1, bottom), ("left", side, 1), ("right", side, 1)):
            self.hint(f"{prefix}hint-{name}-margin", max(w, 0.1), max(h, 0.1))

    def text(self) -> str:
        return svg(200, self.y, STYLE + "\n" + "\n".join(self.parts))


def shape(d: str, colour: str, opacity: float) -> str:
    return f'<path d="{d}" class="ColorScheme-{colour}" fill="currentColor" fill-opacity="{n(opacity)}"/>'


def cell(name: str, x: float, y: float, w: float, h: float, body: str) -> str:
    # The clear rectangle gives the piece its exact size.
    return f'<g id="{name}"><rect x="{n(x)}" y="{n(y)}" width="{n(w)}" height="{n(h)}" fill="#000" fill-opacity="0"/>{body}</g>'


def frame(
    sheet: Sheet,
    prefix: str,
    radius: float,
    fills: list[tuple[str, float]],
    edge: float = 0,
    side: float | None = None,
    mark: tuple[str, float] | None = None,
    inset: float = 0,
    line_width: float = 1,
) -> None:
    """Nine pieces of a round plate. `side` makes the left and right pieces wider,
    so a `mark` (colour, width) stays in the middle of the lower piece; `inset`
    leaves a clear edge around the plate."""
    r, s = radius, side or radius + inset
    mid = mark[1] if mark else 8
    t = line_width
    gap = 6  # between the pieces, so that one never shows in another
    b = r + inset
    y = sheet.row(2 * b + 8 + 2 * gap)
    xs = (0, s + gap, s + gap + mid + gap)
    ys = (y, y + b + gap, y + b + gap + 8 + gap)
    ws, hs = (s, mid, s), (b, 8, b)
    names = (("topleft", "top", "topright"), ("left", "center", "right"), ("bottomleft", "bottom", "bottomright"))
    for i in range(3):
        for j in range(3):
            x0, y0, w, h = xs[j], ys[i], ws[j], hs[i]
            x1, y1 = x0 + w, y0 + h
            full = (x0, y0, w, h)
            x0, x1 = x0 + inset * (j == 0), x1 - inset * (j == 2)
            y0, y1 = y0 + inset * (i == 0), y1 - inset * (i == 2)
            corner, top, left = i != 1 and j != 1, i == 0, j == 0
            if corner:
                # Start on the outer vertical side, round the corner, close the piece.
                ox, oy = (x0, y0) if left else (x1, y0)
                oy = y0 if top else y1
                dx, dy = (1 if left else -1), (1 if top else -1)
                inner_y = y1 if top else y0
                sweep = 1 if (dx * dy) > 0 else 0
                plate = (
                    f"M{n(ox)} {n(inner_y)}A{n(r)} {n(r)} 0 0 {sweep} {n(ox + dx * r)} {n(oy)}"
                    f"H{n(x1 if left else x0)}V{n(inner_y)}Z"
                )
                line = (
                    f"M{n(ox)} {n(inner_y)}A{n(r)} {n(r)} 0 0 {sweep} {n(ox + dx * r)} {n(oy)}"
                    f"H{n(x1 if left else x0)}V{n(oy + dy * t)}H{n(ox + dx * r)}"
                    f"A{n(r - t)} {n(r - t)} 0 0 {1 - sweep} {n(ox + dx * t)} {n(inner_y)}Z"
                )
            else:
                plate = f"M{n(x0)} {n(y0)}H{n(x1)}V{n(y1)}H{n(x0)}Z"
                line = ""
                if i == 0:
                    line = f"M{n(x0)} {n(y0)}H{n(x1)}V{n(y0 + t)}H{n(x0)}Z"
                elif i == 2:
                    line = f"M{n(x0)} {n(y1 - t)}H{n(x1)}V{n(y1)}H{n(x0)}Z"
                elif j == 0:
                    line = f"M{n(x0)} {n(y0)}H{n(x0 + t)}V{n(y1)}H{n(x0)}Z"
                elif j == 2:
                    line = f"M{n(x1 - t)} {n(y0)}H{n(x1)}V{n(y1)}H{n(x1 - t)}Z"
            body = "".join(shape(plate, colour, opacity) for colour, opacity in fills if opacity)
            if edge and line:
                body += shape(line, "Text", edge)
            if mark and i == 2 and j == 1:
                colour, width = mark
                body += (
                    f'<rect x="{n(x0)}" y="{n(full[1] + full[3] - 3.5)}" width="{n(width)}" height="3" rx="1.5" '
                    f'class="ColorScheme-{colour}" fill="currentColor"/>'
                )
            sheet.parts.append(cell(prefix + names[i][j], *full, body))


def shadow(sheet: Sheet, radius: float, reach: float, opacity: float) -> None:
    """Shadow around a plate: the pieces reach under its round corners and stop there."""
    size = radius + reach
    start = radius / size
    steps = 8
    stops = f'<stop offset="{n(start * 0.98)}" stop-opacity="0"/>'
    for i in range(steps + 1):
        k = i / steps
        # A soft fall to exactly nothing at the outer edge.
        value = opacity * (math.exp(-3.2 * k * k) - math.exp(-3.2)) / (1 - math.exp(-3.2))
        stops += f'<stop offset="{n(start + (1 - start) * k)}" stop-opacity="{n(value)}"/>'
    sheet.parts.append(
        f'<defs><radialGradient id="sc" gradientUnits="userSpaceOnUse" cx="0" cy="0" r="{n(size)}">{stops}</radialGradient>'
        f'<linearGradient id="sl" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="{n(size)}">{stops}</linearGradient></defs>'
    )
    y = sheet.row(2 * size + 20)
    far = size + 12
    # Every piece is the lower right corner or the lower side, turned.
    for name, x0, y0, a, b, c, d, ox, oy in (
        ("shadow-topleft", 0, y, -1, 0, 0, -1, size, y + size),
        ("shadow-topright", far, y, 1, 0, 0, -1, far, y + size),
        ("shadow-bottomleft", 0, y + far, -1, 0, 0, 1, size, y + far),
        ("shadow-bottomright", far, y + far, 1, 0, 0, 1, far, y + far),
    ):
        sheet.parts.append(
            f'<g id="{name}"><rect width="{n(size)}" height="{n(size)}" fill="url(#sc)" '
            f'transform="matrix({a} {b} {c} {d} {n(ox)} {n(oy)})"/></g>'
        )
    for name, matrix in (
        ("shadow-top", f"1 0 0 -1 {n(size + 2)} {n(y + size)}"),
        ("shadow-bottom", f"1 0 0 1 {n(size + 2)} {n(y + far)}"),
        ("shadow-left", f"0 1 -1 0 {n(size)} {n(y + size + 2)}"),
        ("shadow-right", f"0 1 1 0 {n(far)} {n(y + size + 2)}"),
    ):
        sheet.parts.append(
            f'<g id="{name}"><rect width="8" height="{n(size)}" fill="url(#sl)" transform="matrix({matrix})"/></g>'
        )
    sheet.hint("shadow-center")
    for side in ("top", "bottom", "left", "right"):
        flat = side in ("top", "bottom")
        sheet.hint(f"shadow-hint-{side}-margin", 1 if flat else reach, reach if flat else 1)


def panel(opacity: float) -> str:
    s = Sheet()
    frame(s, "", 16, [("Background", opacity)], edge=0.12)
    s.margins("", 0, 0)
    s.margins("thick-", 0, 0)
    s.hint("thick-center")
    s.hint("hint-stretch-borders")
    shadow(s, 16, 20, 0.34)
    return s.text()


def popup(radius: float, opacity: float, margin: float) -> str:
    s = Sheet()
    frame(s, "", radius, [("Background", opacity)], edge=0.12)
    s.margins("", margin, margin)
    s.hint("hint-stretch-borders")
    shadow(s, radius, 24, 0.42)
    return s.text()


def tasks() -> str:
    """Buttons of programs: a dot for a running one, a bar for the one in use."""
    s = Sheet()
    for prefix, fills, mark in (
        ("normal-", [], ("Text", 4)),
        ("minimized-", [], ("Text", 4)),
        ("hover-", [("Text", 0.10)], None),
        ("focus-", [("Text", 0.14)], ("Text", 14)),
        ("attention-", [("NeutralText", 0.22)], ("NeutralText", 14)),
        ("progress-", [("Text", 0.20)], None),
    ):
        # A button is as wide as the panel is high, 50; the plate in it is 44.
        side = (50 - mark[1]) / 2 if mark else 18
        frame(s, prefix, 12, fills, side=side, mark=mark, inset=3)
        s.margins(prefix, 6, 6)
    s.hint("hint-stretch-borders")
    return s.text()


def viewitem() -> str:
    s = Sheet()
    for prefix, opacity in (("normal-", 0), ("hover-", 0.08), ("selected-", 0.14), ("selected+hover-", 0.18)):
        frame(s, prefix, 8, [("Text", opacity)])
        s.margins(prefix, 6, 6)
    s.hint("hint-stretch-borders")
    return s.text()


def ring(sheet: Sheet, prefix: str, opacity: float, width: float) -> None:
    """The edge of a field or button under the pointer or in focus, one pixel outside."""
    frame(sheet, prefix, 9, [], edge=opacity, line_width=width)
    sheet.margins(prefix, 1, 1)


def lineedit() -> str:
    s = Sheet()
    frame(s, "base-", 8, [("ViewBackground", 1)], edge=0.18)
    s.margins("base-", 7, 10)
    ring(s, "hover-", 0.34, 1)
    ring(s, "focus-", 0.92, 2)
    ring(s, "focusframe-", 0.92, 2)
    s.hint("hint-focus-over-base")
    s.hint("hint-stretch-borders")
    return s.text()


def button() -> str:
    s = Sheet()
    for prefix, press in (("normal-", 0), ("pressed-", 0.16)):
        frame(s, prefix, 8, [("ButtonBackground", 1), ("Text", 0.06 + press)], edge=0.12)
        s.margins(prefix, 7, 10)
    for prefix, opacity in (("toolbutton-hover-", 0.10), ("toolbutton-pressed-", 0.18)):
        frame(s, prefix, 8, [("Text", opacity)])
        s.margins(prefix, 6, 6)
    for prefix in ("", "toolbutton-"):
        ring(s, prefix + "focus-", 0.92, 2)
    ring(s, "hover-", 0.34, 1)
    s.hint("hint-stretch-borders")
    return s.text()


METADATA = """{
    "KPlugin": {
        "Authors": [{ "Name": "Kinolune project" }],
        "Description": "Panel, popups and buttons of Kinolune OS",
        "Id": "kinolune",
        "License": "MPL-2.0",
        "Name": "Kinolune"
    },
    "X-Plasma-API": "5.0"
}
"""

PLASMARC = """# SPDX-License-Identifier: MPL-2.0
# Generated by distro/desktop/theme/generate.py
[Wallpaper]
defaultWallpaperTheme=Kinolune
defaultFileSuffix=.svg
defaultWidth=3840
defaultHeight=2160

[AdaptiveTransparency]
enabled=true
"""


def files() -> dict[str, str]:
    base = "plasma/desktoptheme/kinolune/"
    out = {base + "metadata.json": METADATA, base + "plasmarc": PLASMARC}
    # "translucent" is used when KWin blurs what is behind, the plain one when it
    # does not (no 3D): there the picture behind must not disturb the text.
    for folder, chrome, dense in (("translucent/", 0.76, 0.82), ("", 0.94, 0.97), ("solid/", 1, 1)):
        out[f"{base}{folder}widgets/panel-background.svg"] = panel(chrome)
        out[f"{base}{folder}dialogs/background.svg"] = popup(16, dense, 8)
        out[f"{base}{folder}widgets/tooltip.svg"] = popup(8, dense, 8)
        out[f"{base}{folder}widgets/background.svg"] = popup(16, dense, 12)
    out[base + "widgets/tasks.svg"] = tasks()
    out[base + "widgets/viewitem.svg"] = viewitem()
    out[base + "widgets/lineedit.svg"] = lineedit()
    out[base + "widgets/button.svg"] = button()
    return out
