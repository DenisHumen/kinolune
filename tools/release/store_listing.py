#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Checks docs/store/app-store.md against the limits of App Store Connect.

  python3 tools/release/store_listing.py
"""
import pathlib
import re
import sys

LIMITS = {"Name": 30, "Subtitle": 30, "Promotional text": 170, "Keywords": 100, "Description": 4000}
LANGUAGES = ("English", "Українська", "Русский")
# App Review 2.3.7: no names of others where people search.
OTHERS = re.compile(r"plex|jellyfin|emby|twitch|infuse|vlc|netflix|apple|iphone", re.I)
# App Review 2.2 and 2.3.10: not a test, and nothing of other stores.
REFUSED = re.compile(r"\b(alpha|beta|coming soon|android|google play|windows)\b|альфа|\bбета\b|\bскоро\b", re.I)


def problems(text):
    parts = re.split(r"^## (.+)$", text, flags=re.M)
    sections = dict(zip(parts[1::2], parts[2::2]))
    for language in LANGUAGES:
        fields = dict(re.findall(r"^### ([^\n]+)\n\n```text\n(.*?)\n```", sections.get(language, ""), re.M | re.S))
        for name, limit in LIMITS.items():
            value = fields.get(name)
            if not value:
                yield f"{language}: no {name}"
                continue
            if len(value) > limit:
                yield f"{language}: {name} is {len(value)} characters, at most {limit}"
            if name != "Description" and OTHERS.search(value):
                yield f"{language}: {name} names somebody else: {OTHERS.search(value).group()}"
            if REFUSED.search(value):
                yield f"{language}: {name} says «{REFUSED.search(value).group()}»"


def main():
    path = pathlib.Path(__file__).resolve().parents[2] / "docs/store/app-store.md"
    found = list(problems(path.read_text(encoding="utf-8")))
    print("\n".join(found) or "store listing: ok")
    return bool(found)


if __name__ == "__main__":
    sys.exit(main())
