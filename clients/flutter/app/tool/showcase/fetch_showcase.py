#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Fetches the artwork of the showcase library (SITE-008) from Wikimedia Commons.

Reads showcase.json next to this script, asks Commons for each poster and
backdrop (a thumbnail of a fixed width), keeps only public-domain and CC BY
files (no ShareAlike, no non-free) and writes into OUT_DIR:

  <id>-poster.<ext>, <id>-backdrop.<ext>, ...  the images
  manifest.json      showcase.json with the local file names of the images
  attribution.json   every image: work, file page, author, license

The images are not kept in git. The screenshot test reads OUT_DIR through
KINOLUNE_SHOWCASE_DIR (test/site_screenshots_test.dart).

  python3 tool/showcase/fetch_showcase.py OUT_DIR
"""

import html
import json
import pathlib
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://commons.wikimedia.org/w/api.php"
UA = {"User-Agent": "kinolune-showcase-fetch/1.0 (open-source media player screenshots)"}
WIDTH = {"poster": 1000, "backdrop": 1920, "still": 1280}
# Commons asks clients to go slowly; it answers 429 to bursts.
PAUSE = 3.0


def _get(url: str, params: dict | None = None) -> bytes:
    if params:
        url += "?" + urllib.parse.urlencode(params)
    for attempt in range(6):
        try:
            req = urllib.request.Request(url, headers=UA)
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code != 429 or attempt == 5:
                raise
            time.sleep(int(e.headers.get("Retry-After") or 0) or 15 * (attempt + 1))
    raise RuntimeError("unreachable")


def _plain(s: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", "", s or "")).strip()


def _allowed(license_name: str) -> bool:
    l = license_name.lower()
    if "sa" in re.split(r"[\s\-]+", l) or "nc" in re.split(r"[\s\-]+", l):
        return False
    return l.startswith("public domain") or l.startswith("pd") or l.startswith("cc0") \
        or re.match(r"^cc by \d", l) is not None


def _info(title: str, width: int) -> dict:
    data = json.loads(_get(API, {
        "action": "query", "format": "json", "titles": title, "prop": "imageinfo",
        "iiprop": "url|extmetadata", "iiurlwidth": width,
        "iiextmetadatafilter": "LicenseShortName|Artist|LicenseUrl",
    }))
    page = next(iter(data["query"]["pages"].values()))
    if "imageinfo" not in page:
        raise SystemExit(f"not on Commons: {title}")
    ii = page["imageinfo"][0]
    meta = ii.get("extmetadata", {})
    return {
        "url": ii.get("thumburl") or ii["url"],
        "page": ii["descriptionurl"],
        "license": _plain(meta.get("LicenseShortName", {}).get("value", "")),
        "licenseUrl": _plain(meta.get("LicenseUrl", {}).get("value", "")),
        "author": _plain(meta.get("Artist", {}).get("value", "")),
    }


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    spec = json.loads((pathlib.Path(__file__).parent / "showcase.json").read_text())
    credits = []

    def fetch(entry: dict, work: str, key: str, name: str) -> str | None:
        title = entry.get(key)
        if not title:
            return None
        info = _info(title, WIDTH[key])
        time.sleep(PAUSE)
        if not _allowed(info["license"]):
            print(f"skip {title}: {info['license']!r} is not PD / CC BY", file=sys.stderr)
            return None
        ext = pathlib.PurePosixPath(urllib.parse.urlparse(info["url"]).path).suffix.lower() or ".jpg"
        file = f"{name}{ext}"
        if not (out / file).exists():
            (out / file).write_bytes(_get(info["url"]))
            time.sleep(PAUSE)
        credits.append({"work": work, "file": title, **info, "saved": file})
        print(f"ok   {file}  ({info['license']})")
        return file

    for m in spec["movies"]:
        m["posterFile"] = fetch(m, m["title"], "poster", f"{m['id']}-poster")
        m["backdropFile"] = fetch(m, m["title"], "backdrop", f"{m['id']}-backdrop")
    for s in spec.get("shows", []):
        s["posterFile"] = fetch(s, s["title"], "poster", f"{s['id']}-poster")
        s["backdropFile"] = fetch(s, s["title"], "backdrop", f"{s['id']}-backdrop")
        for e in s.get("episodes", []):
            e["stillFile"] = fetch(e, f"{s['title']}: {e['title']}", "still",
                                   f"{s['id']}-s{e['season']}e{e['episode']}")

    (out / "manifest.json").write_text(json.dumps(spec, ensure_ascii=False, indent=1))
    (out / "attribution.json").write_text(json.dumps(credits, ensure_ascii=False, indent=1))
    print(f"{len(credits)} images in {out}")


if __name__ == "__main__":
    main()
