#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-061: compares data/programs.toml with what Flathub says today: the program is there, its
# licence, who stands behind the package. Run it before a release; needs the internet, python3.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json, re, sys, tomllib, urllib.request

def get(path):
    request = urllib.request.Request(f"https://flathub.org/api/v2/{path}", headers={"User-Agent": "program-list-check"})
    with urllib.request.urlopen(request, timeout=30) as answer:
        return json.load(answer)

def plain(licence):
    return re.sub(r"[()\s]", "", licence.replace("-or-later", "+").replace("-only", ""))

bad = 0
programs = tomllib.load(open("data/programs.toml", "rb"))["program"]
for p in programs:
    try:
        licence = get(f"appstream/{p['id']}").get("project_license") or ""
        verified = bool(get(f"verification/{p['id']}/status").get("verified"))
    except OSError as e:
        print(f"FAIL {p['id']}: {e}")
        bad += 1
        continue
    closed = licence == "" or licence.startswith("LicenseRef-proprietary")
    wrong = []
    if closed != (p["licence"] == "closed") or not closed and plain(licence) != plain(p["licence"]):
        wrong.append(f"licence {licence}, in the list {p['licence']}")
    if verified != p["verified"]:
        wrong.append(f"verified {verified}, in the list {p['verified']}")
    if wrong:
        print(f"FAIL {p['id']}: {'; '.join(wrong)}")
        bad += 1
print(f"{len(programs) - bad} of {len(programs)} as in the list")
sys.exit(bool(bad))
PY
