#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Checks the store texts of docs/store against the limits of the stores.

  python3 tools/release/store_listing.py
"""
import pathlib
import re
import sys

LIMITS = {"Name": 30, "Subtitle": 30, "Promotional text": 170, "Keywords": 100, "Description": 4000}
# Partner Center shows the first 270 characters of the short description.
MICROSOFT = {"Short description": 270, "Description": 10000, "Product features": 20 * 201, "Search terms": 7 * 31}
# Fields with one thing on a line: how many, and how long each may be.
LINES = {"Product features": (20, 200), "Search terms": (7, 30)}
LANGUAGES = ("English", "Українська", "Русский")
# App Review 2.3.7: no names of others where people search.
OTHERS = re.compile(r"plex|jellyfin|emby|twitch|infuse|vlc|netflix|apple|iphone", re.I)
# App Review 2.2 and 2.3.10: not a test, and nothing of other stores.
REFUSED = re.compile(r"\b(alpha|beta|coming soon|android|google play|windows)\b|альфа|\bбета\b|\bскоро\b", re.I)


def problems(text, limits=LIMITS):
    parts = re.split(r"^## (.+)$", text, flags=re.M)
    sections = dict(zip(parts[1::2], parts[2::2]))
    for language in LANGUAGES:
        fields = dict(re.findall(r"^### ([^\n]+)\n\n```text\n(.*?)\n```", sections.get(language, ""), re.M | re.S))
        for name, limit in limits.items():
            value = fields.get(name)
            if not value:
                yield f"{language}: no {name}"
                continue
            if len(value) > limit:
                yield f"{language}: {name} is {len(value)} characters, at most {limit}"
            if name in LINES:
                count, length = LINES[name]
                lines = value.splitlines()
                if len(lines) > count:
                    yield f"{language}: {name} has {len(lines)} lines, at most {count}"
                yield from (f"{language}: {name}: «{x}» is over {length} characters" for x in lines if len(x) > length)
            if name not in ("Description", "Product features") and OTHERS.search(value):
                yield f"{language}: {name} names somebody else: {OTHERS.search(value).group()}"
            if "http" in value and limits is MICROSOFT:
                yield f"{language}: {name} has an address: Partner Center has fields of its own for them"
            if REFUSED.search(value):
                yield f"{language}: {name} says «{REFUSED.search(value).group()}»"


def main():
    folder = pathlib.Path(__file__).resolve().parents[2] / "docs/store"
    found = [
        f"{name}: {problem}"
        for name, limits in (("app-store.md", LIMITS), ("microsoft-store.md", MICROSOFT))
        for problem in problems((folder / name).read_text(encoding="utf-8"), limits)
    ]
    print("\n".join(found) or "store listing: ok")
    return bool(found)


if __name__ == "__main__":
    sys.exit(main())
