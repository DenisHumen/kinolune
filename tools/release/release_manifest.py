#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the release manifest `releases.json` of one app release (SITE-004).

The sign job of release-app.yml runs it on the assembled release, then signs
the result with the release key (minisign, `file:releases.json`). The Pages
workflow (linux-repo.yml) copies the newest signed pair of each channel to
/updates/app/<channel>/. Clients parse it with pa_update::manifest.

    release_manifest.py --version 0.1.0-alpha.24 --repo DenisHumen/kinolune \
        --assets release/assets --out signature/releases.json

Every asset listed in SHA256SUMS is described (name, sha256, size, URL);
a listed file that is missing or hashes differently is an error. Output is
deterministic for the same input (sorted, fixed key order) apart from
--issued-at, which defaults to now (UTC).
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import re
import sys
from pathlib import Path

SCHEMA = 1
SUMS = "SHA256SUMS"
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$")
REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
# Files that describe the release rather than ship it.
SKIP = {SUMS, SUMS + ".minisig", "releases.json", "releases.json.minisig"}


class ManifestError(Exception):
    pass


def parse_sums(text: str) -> dict[str, str]:
    sums: dict[str, str] = {}
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        m = re.fullmatch(r"([0-9a-fA-F]{64}) [ *](.+)", line)
        if not m:
            raise ManifestError(f"{SUMS} line {n} is malformed")
        digest, name = m.group(1).lower(), m.group(2)
        if sums.get(name, digest) != digest:
            raise ManifestError(f"{name} is listed twice")
        sums[name] = digest
    if not sums:
        raise ManifestError(f"{SUMS} has no entries")
    return sums


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def build(version: str, repo: str, assets: Path, issued_at: str) -> dict:
    if not VERSION_RE.match(version):
        raise ManifestError(f"{version!r} is not a semver version")
    if not REPO_RE.match(repo):
        raise ManifestError(f"{repo!r} is not owner/name")
    tag = f"app-v{version}"
    prerelease = "-" in version
    sums = parse_sums((assets / SUMS).read_text(encoding="utf-8"))
    base = f"https://github.com/{repo}/releases/download/{tag}"
    items = []
    for name in sorted(sums):
        if name in SKIP:
            continue
        if "/" in name or "\\" in name or name.startswith("."):
            raise ManifestError(f"bad asset name {name!r}")
        path = assets / name
        if not path.is_file():
            raise ManifestError(f"{name} is listed in {SUMS} but missing")
        actual = sha256(path)
        if actual != sums[name]:
            raise ManifestError(f"{name}: checksum mismatch")
        items.append(
            {
                "name": name,
                "sha256": actual,
                "size": path.stat().st_size,
                "url": f"{base}/{name}",
            }
        )
    if not items:
        raise ManifestError("no assets")
    return {
        "schema": SCHEMA,
        "product": "app",
        "channel": "beta" if prerelease else "stable",
        "version": version,
        "tag": tag,
        "prerelease": prerelease,
        "issued_at": issued_at,
        "url": f"https://github.com/{repo}/releases/tag/{tag}",
        "assets": items,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--version", required=True)
    ap.add_argument("--repo", required=True, help="owner/name")
    ap.add_argument("--assets", required=True, type=Path, help="dir with SHA256SUMS and the assets")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--issued-at", help="RFC 3339 UTC time (default: now)")
    args = ap.parse_args(argv)
    issued = args.issued_at or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    try:
        doc = build(args.version, args.repo, args.assets, issued)
    except (ManifestError, OSError) as e:
        print(f"release_manifest: {e}", file=sys.stderr)
        return 1
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"{args.out}: {doc['version']} ({doc['channel']}), {len(doc['assets'])} assets")
    return 0


if __name__ == "__main__":
    sys.exit(main())
