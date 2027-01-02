# SPDX-License-Identifier: MPL-2.0
"""Icons of programs, folders and disks (DSN-023).

A program of the system is a plate with one filled sign (DSN-078): graphite with
a silver sign on the dark desktop, silver with a graphite sign on the light one.
Small icons and folders are lines: the drawings of the app (design/icons, most of
them from Lucide) and a few of our own below. Everything else comes from Breeze,
which the themes name as their parent. Programs of other people keep their icon.
"""

import json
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
    "welcome": '<rect x="4.5" y="4" width="15" height="17" rx="2.5"/><path d="M9 4V3h6v1M8.5 13l2.500 2.500 4.500-5"/>',
}

# Filled signs of programs on a grid of 24: G is the ink, C the colour of the plate (holes).
J = 'stroke-linejoin="round" stroke-linecap="round"'
GEAR = "M" + "L".join(
    f"{12 + r * math.sin(math.pi * i / 4 + d):.2f} {12 - r * math.cos(math.pi * i / 4 + d):.2f}"
    for i in range(8)
    for d, r in ((-0.30, 7.3), (-0.185, 9.9), (0.185, 9.9), (0.30, 7.3))
) + "Z"  # fmt: skip
DOTS = "".join(f'<circle cx="{x}" cy="{y}" r="1.15" fill="C"/>' for x in (8.4, 12, 15.6) for y in (12.6, 15.7, 18.6))
DISC = '<circle cx="12" cy="12" r="9.3" fill="G"/>'
FILLED = {
    "folder": '<path d="M3 6.6A1.6 1.6 0 0 1 4.6 5h4.1c.5 0 1 .2 1.3.6L11.2 7h8.2A1.6 1.6 0 0 1 21 8.600V12H3Z" fill="G" opacity="0.55"/><path d="M3 9.8h18v7.6A1.6 1.6 0 0 1 19.4 19H4.6A1.6 1.6 0 0 1 3 17.4Z" fill="G"/>',
    "bag": f'<path d="M8.2 9V7.3a3.8 3.8 0 0 1 7.6 0V9" fill="none" stroke="G" stroke-width="1.7" stroke-linecap="round"/><path d="M5.9 8h12.2a1 1 0 0 1 1 .9l1 10a1.9 1.9 0 0 1-1.9 2.1H5.8a1.9 1.9 0 0 1-1.9-2.1l1-10a1 1 0 0 1 1-.9Z" fill="G"/><path d="M12 11.2v5.6M9.5 14.4l2.5 2.5 2.5-2.5" fill="none" stroke="C" stroke-width="1.7" {J}/>',
    "settings": f'<path d="{GEAR}" fill="G" stroke="G" stroke-width="1" stroke-linejoin="round"/><circle cx="12" cy="12" r="3.1" fill="C"/>',
    "terminal": f'<rect x="2.5" y="4" width="19" height="16" rx="3" fill="G"/><path d="m6.7 9 3.2 3-3.2 3M12.2 15.2h4.6" fill="none" stroke="C" stroke-width="1.8" {J}/>',
    "server": '<rect x="3" y="4" width="18" height="7.2" rx="2.2" fill="G"/><rect x="3" y="12.8" width="18" height="7.2" rx="2.2" fill="G" opacity="0.62"/><circle cx="6.9" cy="7.6" r="1.2" fill="C"/><circle cx="6.9" cy="16.4" r="1.2" fill="C"/><path d="M13 7.6h4.8M13 16.4h4.8" stroke="C" stroke-width="1.5" stroke-linecap="round"/>',
    "welcome": f'<rect x="4" y="4" width="16" height="17" rx="2.6" fill="G"/><rect x="8.3" y="2.5" width="7.4" height="3.6" rx="1.4" fill="G" stroke="C" stroke-width="1.1"/><path d="m8.3 13.3 2.7 2.7 4.9-5.2" fill="none" stroke="C" stroke-width="1.9" {J}/>',
    "picture": '<rect x="2.5" y="4" width="19" height="16" rx="3" fill="G" opacity="0.55"/><circle cx="8" cy="9.2" r="1.9" fill="C"/><path d="M2.5 17l5-4.8 3.6 3.3 4.6-5.3 5.8 6.300V17a3 3 0 0 1-3 3h-13a3 3 0 0 1-3-3Z" fill="G"/>',
    "book": '<path d="M11.3 6.2C9 4.7 6.2 4.4 3 4.700v13.1c3.2-.3 6 0 8.3 1.5Z" fill="G"/><path d="M12.7 6.2C15 4.7 17.8 4.4 21 4.700v13.1c-3.2-.3-6 0-8.3 1.5Z" fill="G" opacity="0.62"/>',
    "calculator": f'<rect x="4.5" y="2.5" width="15" height="19" rx="2.8" fill="G"/><rect x="7.3" y="5.4" width="9.4" height="3.7" rx="1" fill="C"/>{DOTS}',
    "chart": f'<rect x="2.5" y="4" width="19" height="16" rx="3" fill="G"/><path d="M5.5 12.5h3l2-4.7 3.2 8.4 2-3.7h2.8" fill="none" stroke="C" stroke-width="1.7" {J}/>',
    "capture": '<path d="M9 4H7a3 3 0 0 0-3 3v2M15 4h2a3 3 0 0 1 3 3v2M20 15v2a3 3 0 0 1-3 3h-2M9 20H7a3 3 0 0 1-3-3v-2" fill="none" stroke="G" stroke-width="2" stroke-linecap="round"/><circle cx="12" cy="12" r="3.7" fill="G"/>',
    "archive": '<rect x="2.8" y="3.8" width="18.4" height="5.8" rx="1.8" fill="G"/><path d="M4.2 11h15.6v6.8a2.4 2.4 0 0 1-2.4 2.4H6.6a2.4 2.4 0 0 1-2.4-2.4Z" fill="G" opacity="0.62"/><path d="M10 14h4" fill="none" stroke="C" stroke-width="1.8" stroke-linecap="round"/>',
    "info": DISC + '<circle cx="12" cy="7.8" r="1.25" fill="C"/><path d="M12 11.4v5" stroke="C" stroke-width="2.1" stroke-linecap="round"/>',
    "list": '<rect x="3" y="3.5" width="18" height="17" rx="3" fill="G"/><circle cx="7.3" cy="8.2" r="1.1" fill="C"/><circle cx="7.3" cy="12" r="1.1" fill="C"/><circle cx="7.3" cy="15.8" r="1.1" fill="C"/><path d="M10.8 8.2h6.2M10.8 12h6.2M10.8 15.8h6.2" stroke="C" stroke-width="1.6" stroke-linecap="round"/>',
    "smile": DISC + '<circle cx="8.9" cy="9.8" r="1.3" fill="C"/><circle cx="15.1" cy="9.8" r="1.3" fill="C"/><path d="M8 13.900a4.600 4.600 0 0 0 8 0" fill="none" stroke="C" stroke-width="1.8" stroke-linecap="round"/>',
    "television": f'<rect x="2.3" y="3.8" width="19.4" height="13.4" rx="2.8" fill="G"/><path d="M8.3 20.2h7.4" stroke="G" stroke-width="1.9" stroke-linecap="round"/><path d="M10.4 8v5l4.2-2.5Z" fill="C" stroke="C" stroke-width="1.2" {J}/>',
    "file": '<path d="M7.4 2.6h5.8v4.6a2 2 0 0 0 2 2h4.300V19a2.4 2.4 0 0 1-2.4 2.4H7.400A2.4 2.4 0 0 1 5 19V5a2.4 2.4 0 0 1 2.4-2.400Z" fill="G"/><path d="M14.8 2.9 19.2 7.600h-3.8a.6.6 0 0 1-.6-.6Z" fill="G" opacity="0.62"/><path d="M8.600 12.800h6.800M8.600 16.600h4.600" stroke="C" stroke-width="1.6" stroke-linecap="round"/>',
    "camera": '<path d="M8.900 4h6.200a1.500 1.500 0 0 1 1.300.700L17.700 6.800H19A2.500 2.500 0 0 1 21.500 9.300V17.300A2.500 2.500 0 0 1 19 19.800H5A2.500 2.500 0 0 1 2.500 17.300V9.300A2.500 2.500 0 0 1 5 6.800H6.300L7.600 4.700A1.500 1.500 0 0 1 8.900 4Z" fill="G"/><circle cx="12" cy="13" r="4.2" fill="C"/><circle cx="12" cy="13" r="2.3" fill="G"/>',
    "hard-drive": '<path d="M7 4h10a2.300 2.300 0 0 1 2.200 1.600L21.200 12H2.800L4.800 5.600A2.300 2.300 0 0 1 7 4Z" fill="G" opacity="0.62"/><path d="M2.800 13.400h18.400v4.200a2.400 2.400 0 0 1-2.400 2.400H5.200a2.400 2.400 0 0 1-2.400-2.400Z" fill="G"/><circle cx="17.300" cy="16.700" r="1.200" fill="C"/><path d="M6.700 16.700h5" stroke="C" stroke-width="1.5" stroke-linecap="round"/>',
    "scanner": '<path d="M4.600 10.400 18.800 4.600" stroke="G" stroke-width="2.400" stroke-linecap="round" opacity="0.62"/><rect x="2.800" y="12.200" width="18.400" height="7.600" rx="2.400" fill="G"/><circle cx="6.900" cy="16" r="1.200" fill="C"/><path d="M10.800 16h6.600" stroke="C" stroke-width="1.600" stroke-linecap="round"/>',
    "printer": '<path d="M7 7V4.600A1.600 1.600 0 0 1 8.600 3h6.800A1.600 1.600 0 0 1 17 4.600V7Z" fill="G" opacity="0.62"/><rect x="2.600" y="8" width="18.800" height="9.600" rx="2.400" fill="G"/><rect x="6.600" y="12.600" width="10.800" height="9" rx="1.800" fill="C"/><rect x="7.900" y="13.900" width="8.200" height="7" rx="1" fill="G" opacity="0.8"/>',
    "shield": '<path d="M12 2.600 4.400 5.700V12c0 4.400 3.200 7.900 7.600 9.600Z" fill="G"/><path d="M12 2.600 19.600 5.700V12c0 4.400-3.200 7.900-7.600 9.600Z" fill="G" opacity="0.62"/>',
    "question": DISC + f'<path d="M9.500 9.600a2.600 2.600 0 1 1 3.800 2.300c-.800.450-1.300 1-1.300 1.800" fill="none" stroke="C" stroke-width="1.900" {J}/><circle cx="12" cy="16.700" r="1.200" fill="C"/>',
    "lock": '<path d="M8 10.500V7.500a4 4 0 0 1 8 0v3" fill="none" stroke="G" stroke-width="2"/><rect x="4.500" y="10" width="15" height="11" rx="2.800" fill="G"/><circle cx="12" cy="15.500" r="1.700" fill="C"/>',
    "done": DISC + f'<path d="m7.900 12.300 2.900 2.900 5.400-5.900" fill="none" stroke="C" stroke-width="2.100" {J}/>',
    "warning": '<path d="M10.100 3.900a2.200 2.200 0 0 1 3.800 0l7.600 13.300a2.200 2.200 0 0 1-1.900 3.300H4.400a2.200 2.200 0 0 1-1.900-3.300Z" fill="G"/><path d="M12 9v4.300" stroke="C" stroke-width="2.100" stroke-linecap="round"/><circle cx="12" cy="16.800" r="1.250" fill="C"/>',
    "error": DISC + f'<path d="m8.800 8.800 6.400 6.400M15.200 8.800l-6.400 6.400" fill="none" stroke="C" stroke-width="2.100" {J}/>',
}

# The plate: from above, below; the edge: colour and how much of it above, in the middle, below;
# the sign: from above, below; its holes.
FINISH = {
    "dark": ("#5a5a62", "#2c2c31", ("#fff", 0.42, 0.14, 0.10), "#ffffff", "#c2c2cb", "#34343a"),
    "light": ("#ffffff", "#d3d3da", ("#1a1a1b", 0.14, 0.17, 0.30), "#45454b", "#19191c", "#ededf1"),
}

# Signs of the panel and of its popups that design/icons does not have (glyphs.js of the module
# org.kinolune.panel has all of them).
SIGNS = {
    "microphone": '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v3M8.5 21h7"/>',
    "launcher": '<rect x="3" y="3" width="7.5" height="7.5" rx="2"/><rect x="13.5" y="3" width="7.5" height="7.5" rx="2"/><rect x="3" y="13.5" width="7.5" height="7.5" rx="2"/><path d="M14.5 14.200v6.100a.8.8 0 0 0 1.200.7l5.200-3.050a.8.8 0 0 0 0-1.400l-5.200-3.050a.8.8 0 0 0-1.200.700Z" fill="currentColor"/>',
    "wired": '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4M8 8v3M12 8v3M16 8v3"/>',
    "brightness": '<circle cx="12" cy="12" r="4"/><path d="M12 2.500v2M12 19.500v2M2.500 12h2M19.500 12h2M5.300 5.300l1.400 1.400M17.300 17.300l1.400 1.400M5.300 18.700l1.400-1.400M17.300 6.700l1.400-1.400"/>',
    "bluetooth": '<path d="m7 7 10 10-5 4.500v-19L17 7 7 17"/>',
    "night": '<path d="M3 17h18M7 21h10M5.500 17a6.500 6.500 0 0 1 13 0M12 7V3.500M4.900 9.900 3.500 8.500M19.100 9.900l1.400-1.400"/>',
    "dnd": '<circle cx="12" cy="12" r="9"/><path d="M8 12h8"/>',
    "power": '<path d="M12 3v9M6.300 6.700a8 8 0 1 0 11.400 0"/>',
    "sleep": '<path d="M4 9h7l-7 9h7M14 4h6l-6 7h6"/>',
    "restart": '<path d="M21 12a9 9 0 1 1-2.600-6.400L21 8M21 3v5h-5"/>',
    "speed": '<path d="M12 14l4-4M4.500 18a9 9 0 1 1 15 0Z"/>',
    "back10": '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><text x="12" y="15.300" text-anchor="middle" font-family="Inter Variable" font-size="8" font-weight="700" fill="currentColor" stroke="none">10</text>',
    "fwd10": '<path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><text x="12" y="15.300" text-anchor="middle" font-family="Inter Variable" font-size="8" font-weight="700" fill="currentColor" stroke="none">10</text>',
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
    "welcome": ("org.kinolune.welcome",),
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
    for own in (OWN, SIGNS):
        if name in own:
            return own[name], "MPL-2.0"
    text = (GLYPHS / f"{name}.svg").read_text(encoding="utf-8")
    licence = re.search(r"SPDX-License-Identifier: ([\w.-]+(?: AND [\w.-]+)*)", text).group(1)
    body = re.search(r"<svg[^>]*>(.*)</svg>", text, re.S).group(1).strip()
    return body, "MPL-2.0" if licence == "MPL-2.0" else f"MPL-2.0 AND {licence}"


# REUSE-IgnoreEnd


# The outline of the app icon: every plate has it.
PLATE = re.search(r'fill="url\(#room\)" d="([^"]+)"', (ROOT / "design/brand/v3/icon.svg").read_text(encoding="utf-8")).group(1)


def line(body: str, size: float, box: float, colour: str, width: float, dy: float = 0) -> str:
    k = box / 24
    at = (size - box) / 2
    return (
        f'<g transform="translate({n(at)} {n(at + dy)}) scale({n(k)})" fill="none" stroke="{colour}" '
        f'stroke-width="{n(width / k)}" stroke-linecap="round" stroke-linejoin="round">{body.replace("currentColor", colour)}</g>'
    )


def app_icon(name: str, finish: str, colour: str = "") -> str:
    """A plate in the outline of the app's own icon with a filled sign, `colour` for a meaning."""
    above, below, (edge, *light), ink, shade, hole = FINISH[finish]
    stops = "".join(f'<stop offset="{at}" stop-color="{edge}" stop-opacity="{n(o)}"/>' for at, o in zip((0, 0.5, 1), light))
    if colour:
        ink = shade = colour
    sign = FILLED[name].replace('"G"', '"url(#g)"').replace('"C"', f'"{hole}"')
    body = (
        f'<defs><linearGradient id="p" x1="0" y1="0" x2="0" y2="1"><stop stop-color="{above}"/><stop offset="1" stop-color="{below}"/></linearGradient>'
        f'<linearGradient id="e" x1="0" y1="0" x2="0" y2="1">{stops}</linearGradient>'
        f'<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" y1="3" x2="0" y2="21"><stop stop-color="{ink}"/><stop offset="1" stop-color="{shade}"/></linearGradient></defs>\n'
        f'<path d="{PLATE}" fill="url(#p)"/>'
        f'<path d="{PLATE}" transform="translate(13 13) scale(0.9746)" fill="none" stroke="url(#e)" stroke-width="26"/>\n'
        f'<g transform="translate(92 92) scale(35)">{sign}</g>'
    )
    return svg(1024, 1024, body)


def crescent() -> str:
    """The icon of the app for the panel and the menu: its drawing for small sizes, and a thin line
    inside the edge, so that the black plate does not melt into a dark panel."""
    line = (
        f'<path d="{PLATE}" transform="translate(13 13) scale(0.9746)" fill="none" stroke="#f4f4f5" '
        'stroke-opacity="0.22" stroke-width="26"/>\n</svg>'
    )
    return (ROOT / "design/brand/v3/icon-24.svg").read_text(encoding="utf-8").replace("</svg>", line)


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


# --- the signs for QML ---------------------------------------------------------------------------
PANEL = "../lib64/qt6/qml/org/kinolune/panel/"


# REUSE-IgnoreStart
def glyphs() -> str:
    """Every sign of the app and ours by name, for Glyph.qml: one set, one grid, one line."""
    names = sorted({path.stem for path in GLYPHS.glob("*.svg")} | set(OWN) | set(SIGNS))
    rows = []
    for name in names:
        # Ours first: the same name is then drawn in the same way in the icons and in the panel.
        body, _ = glyph(name)
        body = re.sub(r"\s+", " ", body).replace("> <", "><")
        rows.append(f"    {json.dumps(name)}: {json.dumps(body)},")
    return (
        "// SPDX-FileCopyrightText: project_alpha contributors\n"
        "// SPDX-FileCopyrightText: 2026 Lucide Icons and Contributors\n"
        "// SPDX-FileCopyrightText: 2013-present Cole Bemis\n"
        "// SPDX-License-Identifier: MPL-2.0 AND ISC AND MIT\n"
        "// Generated by distro/desktop/theme/generate.py\n"
        ".pragma library\n\n"
        "var signs = {\n" + "\n".join(rows) + "\n};\n"
    )


# REUSE-IgnoreEnd


def files(dark: dict[str, str], light: dict[str, str]) -> dict[str, str]:
    out = {PANEL + "glyphs.js": glyphs()}
    out["icons/kinolune-apps/index.theme"] = index(
        "Kinolune Apps",
        "Small signs of programs, for both colours",
        "",
        {"apps/small": ("Applications", 22, 8, 24)},
        hidden=True,
    )
    for name, icons in APPS.items():
        for icon in icons:
            out[f"icons/kinolune-apps/apps/small/{icon}.svg"] = small_icon(name, dark["text-primary"])
    for icon, (name, _) in MESSAGES.items():
        out[f"icons/kinolune-apps/apps/small/{icon}.svg"] = small_icon(name, dark["text-primary"])
    # In the base theme of all themes: the panel keeps them after a change to Breeze.
    out["icons/hicolor/scalable/apps/kinolune-launcher.svg"] = small_icon("launcher", dark["text-primary"], 12, 0.875)
    out["icons/hicolor/scalable/apps/kinolune-tv-mode.svg"] = small_icon("television", dark["text-primary"], 22)
    for name in ("server", "welcome"):
        for icon in APPS[name]:
            out[f"icons/hicolor/scalable/apps/{icon}.svg"] = app_icon(name, "dark")
    for ident, title, parent, finish, t in (
        ("kinolune", "Kinolune", "breeze-dark", "dark", dark),
        ("kinolune-light", "Kinolune Light", "breeze", "light", light),
    ):
        out[f"icons/{ident}/index.theme"] = index(
            title,
            "Folders and programs of Kinolune OS, the rest from Breeze",
            f"kinolune-apps,{parent}",
            {
                "apps/scalable": ("Applications", 48, 25, 1024),
                "places/small": ("Places", 22, 8, 24),
                "places/scalable": ("Places", 48, 25, 1024),
            },
        )
        for name, icons in APPS.items():
            for icon in icons:
                out[f"icons/{ident}/apps/scalable/{icon}.svg"] = app_icon(name, finish)
        for icon, (name, colour) in MESSAGES.items():
            meaning = "" if colour == "text-primary" else t[colour]
            out[f"icons/{ident}/apps/scalable/{icon}.svg"] = app_icon(name, finish, meaning)
        # Only this program has the crescent (DSN-078); below 25 pixels it is the one of its package.
        # One drawing for all sizes: an icon is looked up by real pixels, so on a television of
        # 300 % the panel asks for 96 and would get the drawing for large sizes, which is thin.
        out[f"icons/{ident}/apps/scalable/app.kinolune.svg"] = crescent()
        for name, icons in PLACES.items():
            for icon in icons:
                out[f"icons/{ident}/places/scalable/{icon}.svg"] = place_icon(name, t)
                out[f"icons/{ident}/places/small/{icon}.svg"] = small_icon(name, t["text-primary"])
    # A name with other characters makes the icon cache of the image invalid.
    bad = [path for path in out if not re.fullmatch(r"[\w./-]+", path, re.ASCII)]
    assert not bad, bad
    return out
