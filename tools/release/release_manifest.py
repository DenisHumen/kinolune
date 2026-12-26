#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the release manifest `releases.json` of one app release (SITE-004, PKG-001).

The sign job of release-app.yml runs it on the assembled release, then signs
the result with the release key (minisign, `file:releases.json`). The Pages
workflow (linux-repo.yml) copies the newest signed pair of each channel to
/updates/app/<channel>/. Clients parse it with pa_update::manifest.

    release_manifest.py --version 0.1.0-alpha.24 --repo DenisHumen/kinolune \
        --assets release/assets --out signature/releases.json

Every asset listed in SHA256SUMS is described (name, sha256, size, URL);
a listed file that is missing or hashes differently, or a name that does not
follow `kinolune-<version>-<rest>` (docs/dev/update-manifests.md), is an
error. Every build carries its `flavor` (ADR-0007, PKG-014); a file that is
neither a known kind of build nor a known document is an error, so nothing is
released unmarked. The `compat` block (PKG-001) — the server API and the sync protocol
this release speaks — is read from the source tree (--root, default: this
checkout), so it cannot drift from the code. Output is deterministic for the
same input (sorted, fixed key order) apart from --issued-at, which defaults
to now (UTC).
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
# What follows `kinolune-<version>-` in an asset name: platform, arch, kind.
ASSET_REST_RE = re.compile(r"^[0-9A-Za-z][0-9A-Za-z._-]*$")
# Builds of the app, by the end of the name: each gets a `flavor` (PKG-014).
BUILDS = (".AppImage", ".apk", ".deb", ".dmg", ".exe", ".rpm", ".tar.gz", ".zip")
# Files about the release: no code of ours inside, so no flavor.
DOCUMENTS = ("-sbom.spdx.json", "-third-party.tar")
FLAVORS = ("store", "full")
ROOT = Path(__file__).resolve().parents[2]
# Where the protocol versions live (PKG-001); see compat_from_source().
CLIENT_API = "core/crates/pa-remote/src/lib.rs"
SERVER_API = "server/src/api.rs"
SYNC_PROTO = "core/crates/pa-sync/src/proto.rs"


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


def _const(root: Path, rel: str, name: str) -> int:
    path = root / rel
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as e:
        raise ManifestError(f"{rel}: {e.strerror or e}") from e
    m = re.search(rf"^pub const {name}: u(?:16|32) = ([0-9]+);", text, re.M)
    if not m:
        raise ManifestError(f"{rel}: no `pub const {name}` literal")
    return int(m.group(1))


def compat_from_source(root: Path) -> dict:
    """The `compat` block: what this release speaks, from the source tree.

    server_api: the app's client speaks API `major` (pa-remote) and works
    with servers whose major is within one of it (ADR-0118,
    pa_discovery::api_compatible), so `min_major`..`max_major`; `minor` is
    the API minor of the server built from the same tree. sync_protocol: the
    LAN/folder sync protocol and the oldest version still spoken
    (pa_sync::proto::MIN_PROTOCOL_VERSION = one below, never below 1).
    """
    client = _const(root, CLIENT_API, "API_MAJOR")
    server = _const(root, SERVER_API, "API_MAJOR")
    if client != server:
        raise ManifestError(f"client API v{client} and server API v{server} differ in one tree")
    sync = _const(root, SYNC_PROTO, "PROTOCOL_VERSION")
    if client < 1 or sync < 1:
        raise ManifestError("protocol versions start at 1")
    return {
        "server_api": {
            "major": client,
            "minor": _const(root, SERVER_API, "API_MINOR"),
            "min_major": max(1, client - 1),
            "max_major": client + 1,
        },
        "sync_protocol": {"version": sync, "min": max(1, sync - 1)},
    }


def asset_flavor(name: str, flavor: str) -> str | None:
    """`flavor` for a build, None for a document of the release."""
    if name.endswith(DOCUMENTS):
        return None
    if name.endswith(BUILDS):
        return flavor
    raise ManifestError(f"{name!r}: neither a build nor a known document, its flavor is unknown (PKG-014)")


def build(
    version: str, repo: str, assets: Path, issued_at: str, compat: dict | None = None, flavor: str = "full"
) -> dict:
    if flavor not in FLAVORS:
        raise ManifestError(f"{flavor!r} is not a flavor ({', '.join(FLAVORS)})")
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
        prefix = f"kinolune-{version}-"
        if not name.startswith(prefix) or not ASSET_REST_RE.match(name[len(prefix):]):
            raise ManifestError(f"{name!r} does not follow {prefix}<platform>-<arch>.<ext>")
        path = assets / name
        if not path.is_file():
            raise ManifestError(f"{name} is listed in {SUMS} but missing")
        actual = sha256(path)
        if actual != sums[name]:
            raise ManifestError(f"{name}: checksum mismatch")
        item = {
            "name": name,
            "sha256": actual,
            "size": path.stat().st_size,
            "url": f"{base}/{name}",
        }
        mark = asset_flavor(name, flavor)
        if mark:
            item["flavor"] = mark
        items.append(item)
    if not items:
        raise ManifestError("no assets")
    doc = {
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
    if compat is not None:
        doc["compat"] = compat
    return doc


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--version", required=True)
    ap.add_argument("--repo", required=True, help="owner/name")
    ap.add_argument("--assets", required=True, type=Path, help="dir with SHA256SUMS and the assets")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--issued-at", help="RFC 3339 UTC time (default: now)")
    ap.add_argument("--root", type=Path, default=ROOT, help="source tree for the compat block (default: this checkout)")
    ap.add_argument("--flavor", choices=FLAVORS, default="full", help="flavor of the builds (GitHub Releases: full)")
    args = ap.parse_args(argv)
    issued = args.issued_at or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    try:
        doc = build(args.version, args.repo, args.assets, issued, compat_from_source(args.root), args.flavor)
    except (ManifestError, OSError) as e:
        print(f"release_manifest: {e}", file=sys.stderr)
        return 1
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"{args.out}: {doc['version']} ({doc['channel']}), {len(doc['assets'])} assets")
    return 0


if __name__ == "__main__":
    sys.exit(main())
