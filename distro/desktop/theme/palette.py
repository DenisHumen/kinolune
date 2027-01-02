# SPDX-License-Identifier: MPL-2.0
"""Colours of the desktop, read from design/tokens (DSN-023)."""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

# Values of the OS design that the tokens do not have yet, WP-1 and WP-3 of
# docs/design/os-v3/IMPLEMENTATION.md.
OWN = {
    "onyx": {"bg-rail": "#0e0e10", "selection": "#66666c", "on-selection": "#f4f4f5"},
    "onyx-light": {"bg-rail": "#ebebef", "selection": "#6e6e6f", "on-selection": "#fdfdff"},
}


def palette(name: str) -> dict[str, str]:
    css = (ROOT / "design/tokens/generated/web/tokens.css").read_text(encoding="utf-8")
    block = re.search(rf'\[data-palette="{name}"\] \{{(.*?)\}}', css, re.S)
    if not block:
        sys.exit(f"no {name} palette in tokens.css")
    return dict(re.findall(r"--pa-([\w-]+): (#[0-9a-f]{6});", block.group(1))) | OWN[name]


def rgb(value: str) -> str:
    return ",".join(str(int(value[i : i + 2], 16)) for i in (1, 3, 5))


def mix(below: str, above: str, part: float) -> str:
    def one(i: int) -> int:
        low, high = int(below[i : i + 2], 16), int(above[i : i + 2], 16)
        return round(low + (high - low) * part)

    return "#" + "".join(f"{one(i):02x}" for i in (1, 3, 5))
