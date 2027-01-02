# SPDX-License-Identifier: MPL-2.0
"""Icons of programs, folders and disks (DSN-023).

A program is a dark tile with one line drawing, a folder is a plate of the
colour of the desktop. The drawings are the ones of the app (design/icons, most
of them from Lucide) and a few of our own below. Everything else comes from
Breeze, which the themes name as their parent.
"""

import math
import re

from palette import ROOT, mix
from svg import n, svg

GLYPHS = ROOT / "design/icons/svg"

# Our own drawings on the same grid of 24 for what the app has no icon of.
OWN = {
    "archive": '<rect x="3" y="4" width="18" height="5" rx="1.5"/><path d="M5 9v9a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V9M10 13h4"/>',
    "bag": '<path d="M5.5 8h13l1 10.8a2 2 0 0 1-2 2.2h-11a2 2 0 0 1-2-2.2ZM8.5 11V7a3.5 3.5 0 0 1 7 0v4"/>',
    "book": '<path d="M5 18.5V5a2 2 0 0 1 2-2h12v13H7.5A2.5 2.5 0 0 0 5 18.5 2.5 2.5 0 0 0 7.5 21H19M9 7.5h6"/>',
    "calculator": '<rect x="5" y="3" width="14" height="18" rx="2"/><path d="M9 7.5h6M9 12h.01M12 12h.01M15 12h.01M9 16h.01M12 16h.01M15 16h.01"/>',
    "camera": '<path d="M4 8h2.5L8.5 5h7l2 3H20a1.5 1.5 0 0 1 1.5 1.500V18a1.5 1.5 0 0 1-1.5 1.500H4A1.5 1.5 0 0 1 2.5 18V9.500A1.5 1.5 0 0 1 4 8Z"/><circle cx="12" cy="13.5" r="3.25"/>',
    "capture": '<path d="M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2"/><circle cx="12" cy="12" r="3"/>',
    "chart": '<path d="M3 12h4l3-7 4 14 3-7h4"/>',
    "file": '<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8ZM14 3v5h5M9 13h6M9 17h4"/>',
    "picture": '<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="8.5" cy="9.5" r="1.5"/><path d="m4 18 5-5 3.5 3.500L16 12l4.5 5"/>',
    "printer": '<path d="M7 9V4h10v5M7 17H5a2 2 0 0 1-2-2v-4a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2h-2M7 14h10v6H7Z"/>',
    "done": '<circle cx="12" cy="12" r="9"/><path d="m8 12.500 2.800 2.800L16 9.500"/>',
    "question": '<circle cx="12" cy="12" r="9"/><path d="M9.300 9.200a2.800 2.800 0 1 1 4 2.600c-.9.500-1.300 1-1.300 2M12 17h.01"/>',
    "scanner": '<rect x="3" y="13" width="18" height="6" rx="2"/><path d="M5 13 18 5M7 16h.01M11 16h6"/>',
    "shield": '<path d="M12 3 5 5.800V12c0 4 3 7.2 7 9 4-1.8 7-5 7-9V5.800Z"/>',
    "smile": '<circle cx="12" cy="12" r="9"/><path d="M8.5 14a4 4 0 0 0 7 0M9 9.500h.01M15 9.500h.01"/>',
    "stick": '<path d="M9 7V3h6v4M7 7h10v12a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2Z"/>',
    "template": '<rect x="4" y="3" width="16" height="18" rx="2"/><path d="M4 8h16M10 8v13"/>',
    "trash-full": '<path d="M5 6v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V6Z" fill="currentColor"/><path d="M3 6h18M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/>',
    "terminal": '<path d="m5 7 5 5-5 5M12.5 17H19"/>',
}

# Glyph: the icon names that programs use for it.
APPS = {
    # Not "preferences-system": its children (Bluetooth, network) would all get this gear.
    "settings": ("systemsettings", "org.kde.systemsettings"),
    "folder": ("org.kde.dolphin", "system-file-manager"),
    "terminal": ("utilities-terminal", "org.kde.konsole"),
    "bag": ("plasmadiscover", "system-software-install"),
    "archive": ("ark", "utilities-file-archiver"),
    "capture": ("spectacle", "org.kde.spectacle"),
    "chart": ("utilities-system-monitor", "org.kde.plasma-systemmonitor"),
    "info": ("hwinfo", "org.kde.kinfocenter"),
    "list": ("kmenuedit",),
    "smile": ("preferences-desktop-emoticons",),
    "television": ("video-television",),
    "picture": ("gwenview", "org.kde.gwenview"),
    "book": ("okular", "org.kde.okular"),
    "file": ("kwrite", "org.kde.kwrite", "kate", "accessories-text-editor"),
    "calculator": ("kcalc", "org.kde.kcalc", "accessories-calculator"),
    "camera": ("org.kde.plasma.camera", "plasma-camera", "camera-web-app"),
    "hard-drive": ("partitionmanager", "org.kde.partitionmanager"),
    "scanner": ("org.kde.skanpage", "skanpage"),
    "printer": ("printer",),
    "shield": ("preferences-security-firewall",),
    "server": ("org.kinolune.server-setup",),
}

# What a message or a question of any program shows: the same tile, the drawing in
# the colour of its meaning (the colour of the text when there is none).
MESSAGES = {
    "dialog-information": ("info", "text-primary"),
    "dialog-question": ("question", "text-primary"),
    "dialog-password": ("lock", "text-primary"),
    "dialog-positive": ("done", "status-success"),
    "dialog-warning": ("warning", "status-warning"),
    "dialog-error": ("error", "status-danger"),
}

PLACES = {
    "folder": ("folder", "folder-open", "inode-directory", "folder-blue"),
    "home": ("user-home", "folder-home"),
    "desktop": ("user-desktop", "folder-desktop"),
    "download": ("folder-download", "folder-downloads"),
    "file": ("folder-documents", "folder-text"),
    "picture": ("folder-pictures", "folder-images"),
    "music": ("folder-music", "folder-sound"),
    "movie": ("folder-videos", "folder-video"),
    "library": ("folder-library", "kinolune-media"),
    "profiles": ("folder-public", "folder-publicshare"),
    "template": ("folder-templates",),
    "server": ("network-server", "folder-remote"),
    "network-share": ("network-workgroup", "folder-network"),
    "delete": ("user-trash",),
    "trash-full": ("user-trash-full",),
    "hard-drive": ("drive-harddisk", "drive-harddisk-root"),
    "stick": ("drive-removable-media", "drive-removable-media-usb"),
}


# REUSE-IgnoreStart
def glyph(name: str) -> tuple[str, str]:
    """The inside of a drawing and its licence."""
    if name in OWN:
        return OWN[name], "MPL-2.0"
    text = (GLYPHS / f"{name}.svg").read_text(encoding="utf-8")
    licence = re.search(r"SPDX-License-Identifier: ([\w.-]+(?: AND [\w.-]+)*)", text).group(1)
    body = re.search(r"<svg[^>]*>(.*)</svg>", text, re.S).group(1).strip()
    return body, "MPL-2.0" if licence == "MPL-2.0" else f"MPL-2.0 AND {licence}"


# REUSE-IgnoreEnd


def superellipse(size: float, inset: float, power: float = 5) -> str:
    """The shape of the tiles, |x|^5 + |y|^5 = 1, as a smooth polygon."""
    half = size / 2 - inset
    points = []
    for i in range(96):
        a = 2 * math.pi * i / 96
        c, s = math.cos(a), math.sin(a)
        x = math.copysign(abs(c) ** (2 / power), c) * half + size / 2
        y = math.copysign(abs(s) ** (2 / power), s) * half + size / 2
        points.append(f"{x:.2f} {y:.2f}")
    return "M" + "L".join(points) + "Z"


def line(body: str, size: float, box: float, colour: str, width: float, dy: float = 0) -> str:
    k = box / 24
    at = (size - box) / 2
    return (
        f'<g transform="translate({n(at)} {n(at + dy)}) scale({n(k)})" fill="none" stroke="{colour}" '
        f'stroke-width="{n(width / k)}" stroke-linecap="round" stroke-linejoin="round">{body.replace("currentColor", colour)}</g>'
    )


def app_icon(name: str, colour: str = "#f4f4f5") -> str:
    body, licence = glyph(name)
    tile = (
        f'<path d="{superellipse(48, 1.5)}" fill="#141416"/>'
        f'<path d="{superellipse(48, 2)}" fill="none" stroke="#f4f4f5" stroke-opacity="0.16"/>'
    )
    return svg(48, 48, tile + "\n" + line(body, 48, 25, colour, 2), licence)


def place_icon(name: str, t: dict[str, str]) -> str:
    body, licence = glyph(name)
    ink = t["text-primary"]
    dark = ink == "#f4f4f5"
    plate = mix(t["bg-elevated"], ink, 0.03) if dark else t["bg-elevated"]
    tile = (
        f'<rect x="1.5" y="6.5" width="45" height="35" rx="6.5" fill="{plate}" '
        f'stroke="{mix(t["bg-base"], ink, 0.2)}"/>'
    )
    return svg(48, 48, tile + "\n" + line(body, 48, 21, mix(plate, ink, 0.86), 1.75), licence)


def small_icon(name: str, ink: str, box: float = 20, width: float = 1.6) -> str:
    """Lines only, for 16 to 24 pixels; Plasma gives them the colour of the text."""
    body, licence = glyph(name)
    style = f'<style type="text/css" id="current-color-scheme">.ColorScheme-Text{{color:{ink}}}</style>\n'
    drawing = line(body, 24, box, "currentColor", width).replace("<g ", '<g class="ColorScheme-Text" ', 1)
    return svg(24, 24, style + drawing, licence)


# REUSE-IgnoreStart
def index(name: str, comment: str, parents: str, dirs: dict[str, tuple[str, int, int, int]], hidden: bool = False) -> str:
    lines = [
        "# SPDX-License-Identifier: MPL-2.0",
        "# Generated by distro/desktop/theme/generate.py",
        "[Icon Theme]",
        f"Name={name}",
        f"Comment={comment}",
        *([f"Inherits={parents}"] if parents else []),
        *(["Hidden=true"] if hidden else ["Example=folder"]),
        "FollowsColorScheme=true",
        f"Directories={','.join(dirs)}",
    ]
    for path, (context, size, low, high) in dirs.items():
        lines += ["", f"[{path}]", f"Context={context}", f"Size={size}", "Type=Scalable", f"MinSize={low}", f"MaxSize={high}"]
    return "\n".join(lines) + "\n"


# REUSE-IgnoreEnd


def files(dark: dict[str, str], light: dict[str, str]) -> dict[str, str]:
    out = {
        "icons/kinolune-apps/index.theme": index(
            "Kinolune Apps",
            "Programs, for both colours",
            "",
            {"apps/small": ("Applications", 22, 8, 24), "apps/scalable": ("Applications", 48, 25, 1024)},
            hidden=True,
        )
    }
    for name, icons in APPS.items():
        for icon in icons:
            out[f"icons/kinolune-apps/apps/scalable/{icon}.svg"] = app_icon(name)
            out[f"icons/kinolune-apps/apps/small/{icon}.svg"] = small_icon(name, dark["text-primary"])
    for icon, (name, colour) in MESSAGES.items():
        out[f"icons/kinolune-apps/apps/scalable/{icon}.svg"] = app_icon(name, dark[colour])
        out[f"icons/kinolune-apps/apps/small/{icon}.svg"] = small_icon(name, dark["text-primary"])
    # In the base theme of all themes: the panel keeps them after a change to Breeze.
    out["icons/hicolor/scalable/apps/kinolune-launcher.svg"] = small_icon("grid", dark["text-primary"], 12.5, 0.95)
    out["icons/hicolor/scalable/apps/kinolune-tv-mode.svg"] = small_icon("television", dark["text-primary"], 22)
    out["icons/hicolor/scalable/apps/org.kinolune.server-setup.svg"] = app_icon("server")
    for ident, title, parent, t in (
        ("kinolune", "Kinolune", "breeze-dark", dark),
        ("kinolune-light", "Kinolune Light", "breeze", light),
    ):
        out[f"icons/{ident}/index.theme"] = index(
            title,
            "Folders and programs of Kinolune OS, the rest from Breeze",
            f"kinolune-apps,{parent}",
            {"places/small": ("Places", 22, 8, 24), "places/scalable": ("Places", 48, 25, 1024)},
        )
        for name, icons in PLACES.items():
            for icon in icons:
                out[f"icons/{ident}/places/scalable/{icon}.svg"] = place_icon(name, t)
                out[f"icons/{ident}/places/small/{icon}.svg"] = small_icon(name, t["text-primary"])
    # A name with other characters makes the icon cache of the image invalid.
    bad = [path for path in out if not re.fullmatch(r"[\w./-]+", path, re.ASCII)]
    assert not bad, bad
    return out
