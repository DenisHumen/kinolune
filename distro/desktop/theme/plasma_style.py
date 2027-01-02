# SPDX-License-Identifier: MPL-2.0
"""The Plasma style: panel, popups, tooltips, task buttons and list rows.

Everything that is not here comes from the stock style of Plasma, which takes
the colours of our scheme. Colours are classes of the colour scheme. The light
desktop has its own copy for what the scheme cannot say: a white upper edge, a
thin line outside, a weaker shadow (docs/design/os-v3/panel/README.md, part 2).
"""

import math
from typing import NamedTuple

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


class Mark(NamedTuple):
    """The mark of a window under the icon of its program."""

    width: float
    opacity: float
    up: float  # from the lower side of the cell

    def draw(self, x: float, bottom: float) -> str:
        return (
            f'<rect x="{n(x)}" y="{n(bottom - self.up - 4)}" width="{n(self.width)}" height="4" rx="2" '
            f'class="ColorScheme-Text" fill="currentColor" fill-opacity="{n(self.opacity)}"/>'
        )


class Edge(NamedTuple):
    """Light falls on a plate from above: its edge is bright on top and weak below."""

    top: float
    side: float
    bottom: float
    white: bool = False  # the upper edge is white and not the colour of the text

    @staticmethod
    def stop(at: float, opacity: float, white: bool = False) -> str:
        colour = 'stop-color="#fff"' if white else 'class="ColorScheme-Text" stop-color="currentColor"'
        return f'<stop offset="{n(at)}" {colour} stop-opacity="{n(opacity)}"/>'

    def fill(self, ident: str, y0: float, y1: float, upper: bool) -> str:
        """The gradient of an upper or a lower corner."""
        stops = (
            self.stop(0, self.top, self.white) + self.stop(1, self.side)
            if upper
            else self.stop(0, self.side) + self.stop(1, self.bottom)
        )
        return (
            f'<linearGradient id="{ident}" gradientUnits="userSpaceOnUse" x1="0" y1="{n(y0)}" x2="0" y2="{n(y1)}">{stops}</linearGradient>'
        )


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
    edge: float | Edge = 0,
    side: float | None = None,
    mark: Mark | None = None,
    inset: float = 0,
    flank: float | None = None,
    line_width: float = 1,
) -> None:
    """Nine pieces of a round plate. `side` makes the left and right pieces wider,
    so a `mark` stays in the middle of the lower piece; `inset`
    leaves a clear edge around the plate, `flank` another one at its sides."""
    flank = inset if flank is None else flank
    r, s = radius, side or radius + flank
    mid = mark.width if mark else 8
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
            x0, x1 = x0 + flank * (j == 0), x1 - flank * (j == 2)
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
            if isinstance(edge, Edge):
                if corner:
                    ident = f"{prefix}e{i}{j}"
                    body += f'<defs>{edge.fill(ident, y0, y1, top)}</defs><path d="{line}" fill="url(#{ident})"/>'
                elif top and edge.white:
                    body += f'<path d="{line}" fill="#fff" fill-opacity="{n(edge.top)}"/>'
                elif line:
                    body += shape(line, "Text", edge.top if top else edge.bottom if i == 2 else edge.side)
            elif edge and line:
                body += shape(line, "Text", edge)
            if mark and i == 2 and j == 1:
                body += mark.draw(x0, full[1] + full[3])
            sheet.parts.append(cell(prefix + names[i][j], *full, body))


def shadow(sheet: Sheet, radius: float, drop: float, blur: float, colour: str, opacity: float, line: float = 0) -> None:
    """The shadow of a round plate, `drop` lower than the plate, as wide as `blur` of CSS. Nothing of
    it lies under the plate, which is clear. `line` is a thin edge outside of the plate."""
    sigma, r = blur / 2, radius
    assert drop <= r

    def part(distance: float) -> float:
        """How dark it is at this distance from the edge of the shadow; exactly nothing at `blur`."""

        def at(d: float) -> float:
            return math.erfc(d / (sigma * math.sqrt(2))) / 2

        return opacity * (at(distance) - at(blur)) / (1 - at(blur))

    def stops(start: float, end: float, lead: float = 0) -> str:
        """Distances `start` to `end` over the gradient; `lead` is the clear part before them."""
        size = lead + end - start
        return "".join(
            f'<stop offset="{n((lead + (end - start) * i / 12) / size)}" stop-color="{colour}" '
            f'stop-opacity="{n(part(start + (end - start) * i / 12))}"/>'
            for i in range(13)
        )

    def linear(ident: str, x1: float, y1: float, x2: float, y2: float, body: str) -> str:
        return (
            f'<linearGradient id="{ident}" gradientUnits="userSpaceOnUse" x1="{n(x1)}" y1="{n(y1)}" x2="{n(x2)}" y2="{n(y2)}">'
            f"{body}</linearGradient>"
        )

    up, down, wide = blur - drop, blur + drop, r + blur
    high, low = up + r + drop, r + down  # the heights of the upper and the lower corner
    ball = f'gradientUnits="userSpaceOnUse" r="{n(wide)}"'
    sheet.parts.append(
        "<defs>"
        f'<radialGradient id="st" {ball} cx="{n(wide)}" cy="{n(high)}">{stops(-drop, blur, r - drop)}</radialGradient>'
        f'<radialGradient id="sb" {ball} cx="{n(wide)}" cy="{n(drop)}">{stops(-drop, blur, r - drop)}</radialGradient>'
        + linear("ss", blur, 0, 0, 0, stops(0, blur))
        + linear("su", 0, up, 0, 0, stops(drop, blur))
        + linear("sd", 0, 0, 0, down, stops(-drop, blur))
        + "</defs>"
    )
    edge = f'class="ColorScheme-Text" fill="currentColor" fill-opacity="{n(line)}"'

    def ring(y: float, sweep: int) -> str:
        """A quarter of the thin edge; y is where the straight side begins."""
        if not line:
            return ""
        d = -1 if sweep else 1  # towards the plate's upper or lower side
        return (
            f'<path d="M{n(blur - 1)} {n(y)}A{n(r + 1)} {n(r + 1)} 0 0 {sweep} {n(wide)} {n(y + d * (r + 1))}V{n(y + d * r)}'
            f'A{n(r)} {n(r)} 0 0 {1 - sweep} {n(blur)} {n(y)}Z" {edge}/>'
        )

    x = blur + r - math.sqrt(r * r - drop * drop)  # the side of the plate where the round part of the shadow begins
    top = (
        f'<path fill="url(#st)" fill-rule="evenodd" d="M0 0H{n(wide)}V{n(high)}H0Z'
        f'M{n(blur)} {n(high)}V{n(up + r)}A{n(r)} {n(r)} 0 0 1 {n(wide)} {n(up)}V{n(high)}Z"/>'
        + ring(up + r, 1)
        + (f'<rect x="{n(blur - 1)}" y="{n(up + r)}" width="1" height="{n(drop)}" {edge}/>' if line else "")
    )
    bottom = (
        f'<path fill="url(#ss)" d="M0 0H{n(blur)}A{n(r)} {n(r)} 0 0 0 {n(x)} {n(drop)}H0Z"/>'
        f'<path fill="url(#sb)" d="M0 {n(drop)}H{n(x)}A{n(r)} {n(r)} 0 0 0 {n(wide)} {n(r)}V{n(low)}H0Z"/>' + ring(0, 0)
    )
    for side, height, body in (("top", high, top), ("bottom", low, bottom)):
        y = sheet.row(height)
        for end, matrix in (("left", f"1 0 0 1 0 {n(y)}"), ("right", f"-1 0 0 1 {n(2 * wide + 8)} {n(y)}")):
            sheet.parts.append(f'<g id="shadow-{side}{end}"><g transform="matrix({matrix})">{body}</g></g>')
    for side, w, h, fill, thin in (
        ("top", 8, up, "su", (0, up - 1, 8, 1)),
        ("bottom", 8, down, "sd", (0, 0, 8, 1)),
        ("left", blur, 8, "ss", (blur - 1, 0, 1, 8)),
    ):
        body = f'<rect width="{n(w)}" height="{n(h)}" fill="url(#{fill})"/>'
        if line:
            body += '<rect x="{}" y="{}" width="{}" height="{}" {}/>'.format(*(n(v) for v in thin), edge)
        y = sheet.row(h)
        sheet.parts.append(f'<g id="shadow-{side}"><g transform="translate(0 {n(y)})">{body}</g></g>')
        if side == "left":
            sheet.parts.append(f'<g id="shadow-right"><g transform="matrix(-1 0 0 1 {n(2 * w + 8)} {n(y)})">{body}</g></g>')
    sheet.hint("shadow-center")
    for side, size in (("top", up), ("bottom", down), ("left", blur), ("right", blur)):
        flat = side in ("top", "bottom")
        sheet.hint(f"shadow-hint-{side}-margin", 1 if flat else size, size if flat else 1)


class Look(NamedTuple):
    """What differs between the dark and the light desktop beside the colours of the scheme."""

    edge: Edge
    shadow: tuple[str, float]
    line: float  # the thin edge outside of a plate
    in_use: float  # plate of the program in use


DARK = Look(Edge(0.26, 0.12, 0.07), ("#000", 0.45), 0, 0.14)
LIGHT = Look(Edge(1, 0.12, 0.18, white=True), ("#040406", 0.16), 0.10, 0.11)


def panel(look: Look, opacity: float) -> str:
    """56 high. Plasma itself adds 4 at both ends and keeps 4 between the applets; 4 above and below
    come from here, so that a cell is 48."""
    s = Sheet()
    frame(s, "", 20, [("Background", opacity)], edge=look.edge)
    s.margins("", 4, 0)
    # Plasma moves a press on the edge of the screen this far into the panel, plus 4. Without the
    # side margin it lands on the very first pixel of the menu, which does not take it.
    s.margins("thick-", 4, 4)
    s.hint("thick-center")
    s.hint("hint-stretch-borders")
    shadow(s, 20, 12, 32, *look.shadow, line=look.line)
    return s.text()


def popup(look: Look, opacity: float, margin: float, radius: float = 20) -> str:
    s = Sheet()
    frame(s, "", radius, [("Background", opacity)], edge=look.edge)
    s.margins("", margin, margin)
    s.hint("hint-stretch-borders")
    shadow(s, radius, 12, 32, *look.shadow, line=look.line)
    return s.text()


def tooltip(look: Look, opacity: float) -> str:
    s = Sheet()
    frame(s, "", 12, [("Background", opacity)], edge=look.edge)
    s.margins("", 8, 10)
    s.hint("hint-stretch-borders")
    shadow(s, 12, 4, 16, *look.shadow, line=look.line)
    return s.text()


def tasks(look: Look) -> str:
    """Programs in the stock task list, which is what stands in the panel when our own applet does
    not load. A cell is 52x56 with a plate of 48x48 in it. The list knows one window or several:
    one mark, or a mark with a dot on each side. In use: a plate and a long mark."""
    s = Sheet()
    short, long = Mark(8, 0.64, 7), Mark(18, 1, 7)
    for prefix, plate, mark in (
        ("normal-", 0, short),
        ("normal-hover-", 0.10, short),
        ("minimized-", 0, short),
        ("minimized-hover-", 0.10, short),
        ("focus-", look.in_use, long),
        ("focus-hover-", look.in_use + 0.04, long),
        ("attention-", 0.24, long),
        ("attention-hover-", 0.28, long),
        ("launcher-hover-", 0.10, None),
        ("hover-", 0.10, None),
        ("progress-", 0.20, None),
    ):
        # The plate stands 4 from above and below and 2 from the sides. 15 and not 16: the corners
        # must leave room for the long mark between them.
        side = (52 - (mark.width if mark else 8)) / 2
        frame(s, prefix, 15, [("Text", plate)], side=side, mark=mark, inset=4, flank=2)
        s.margins(prefix, 8, 2, 14)
    y = s.row(11)
    dots = "".join(
        f'<rect x="{x}" y="{n(y)}" width="4" height="4" rx="2" class="ColorScheme-Text" fill="currentColor" fill-opacity="0.64"/>'
        for x in (0, 28)
    )
    for side in ("bottom", "top", "left", "right"):
        if side != "bottom":
            s.hint(f"group-expander-{side}", 0.1, 0.1)
    s.parts.append(cell("group-expander-bottom", 0, y, 32, 11, dots))
    s.hint("hint-stretch-borders")
    return s.text()


def tabbar() -> str:
    """What Plasma puts behind an applet whose popup is open, or that has the keyboard: a plate of 48
    instead of the stock line on the edge. The same pieces mark a tab in popups: those of a header
    keep a line, those of a footer get the plate."""
    s = Sheet()
    for side, inset, flank in (("south", 4, 0), ("east", 0, 4), ("west", 0, 4)):
        prefix = f"{side}-active-tab-"
        frame(s, prefix, 16, [("Text", 0.16)], inset=inset, flank=flank)
        s.margins(prefix, 4, 4)
    y = s.row(12)
    for i, piece in enumerate(("topleft", "top", "topright", "left", "center", "right", "bottomleft", "bottom", "bottomright")):
        col, line = i % 3, i // 3
        x0, y0 = col * 8, y + line * 4
        # The line is the lowest 2 pixels, short of both ends, round at them.
        bar = {"bottomleft": (2, 2), "bottom": (0, 4), "bottomright": (0, 2)}.get(piece)
        body = f'<rect x="{x0 + bar[0]}" y="{n(y0 + 2)}" width="{bar[1]}" height="2" class="ColorScheme-Text" fill="currentColor"/>' if bar else ""
        s.parts.append(cell(f"north-active-tab-{piece}", x0, y0, 4, 4, body))
    s.margins("north-active-tab-", 4, 4)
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
        "Id": "@ID@",
        "License": "MPL-2.0",
        "Name": "@NAME@"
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
    out = {}
    for ident, title, look in (("kinolune", "Kinolune", DARK), ("kinolune-light", "Kinolune Light", LIGHT)):
        base = f"plasma/desktoptheme/{ident}/"
        out[base + "metadata.json"] = METADATA.replace("@ID@", ident).replace("@NAME@", title)
        out[base + "plasmarc"] = PLASMARC
        # "translucent" is used when KWin blurs what is behind, the plain one when it does not (no 3D):
        # there the picture behind must not disturb the text. "solid" is for a maximised window.
        for folder, chrome, dense in (("translucent/", 0.82, 0.82), ("", 0.94, 1), ("solid/", 1, 1)):
            out[f"{base}{folder}widgets/panel-background.svg"] = panel(look, chrome)
            out[f"{base}{folder}dialogs/background.svg"] = popup(look, dense, 8)
            out[f"{base}{folder}widgets/tooltip.svg"] = tooltip(look, dense)
            out[f"{base}{folder}widgets/background.svg"] = popup(look, dense, 12)
        out[base + "widgets/tasks.svg"] = tasks(look)
        out[base + "widgets/tabbar.svg"] = tabbar()
        out[base + "widgets/viewitem.svg"] = viewitem()
        out[base + "widgets/lineedit.svg"] = lineedit()
        out[base + "widgets/button.svg"] = button()
    return out
