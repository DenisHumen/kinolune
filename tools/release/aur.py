#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Fills the PKGBUILD of kinolune-bin from a release (PKG-004). Publishes nothing.

    aur.py --version 0.1.0-alpha.30 --sums release/assets/SHA256SUMS --out aur/PKGBUILD

SHA256SUMS is the file that gets the release signature; the checksums of the
two .deb packages come from it. `pkgver` cannot hold a hyphen:
0.1.0-alpha.30 becomes 0.1.0alpha.30, which pacman sorts before 0.1.0
(packaging/aur/test.sh checks the order with vercmp).
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
TEMPLATE = ROOT / "packaging/aur/kinolune-bin/PKGBUILD.in"
# pacman architecture -> Debian architecture of the file it repacks.
ARCHS = {"x86_64": "amd64", "aarch64": "arm64"}


def pkgver(version: str) -> str:
    if not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", version):
        raise ValueError(f"not a release version: {version}")
    return version.replace("-", "", 1)


def listed(sums: str) -> dict[str, str]:
    """SHA256SUMS: `<hash>  <name>` or `<hash> *<name>`."""
    pairs = (line.split(maxsplit=1) for line in sums.splitlines() if line.strip())
    return {name.lstrip("*").strip(): digest for digest, name in pairs}


def render(version: str, sums: str, template: str) -> str:
    text = template.replace("@VERSION@", version).replace("@PKGVER@", pkgver(version))
    files = listed(sums)
    for arch, deb in ARCHS.items():
        name = f"kinolune-{version}-linux-{deb}.deb"
        digest = files.get(name, "")
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            raise ValueError(f"no checksum of {name} in SHA256SUMS")
        text = text.replace(f"@SHA256_{arch.upper()}@", digest)
    if left := re.findall(r"@[A-Z0-9_]+@", text):
        raise ValueError(f"unknown placeholders: {', '.join(left)}")
    return text


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--sums", type=pathlib.Path, required=True)
    parser.add_argument("--out", type=pathlib.Path, required=True)
    args = parser.parse_args()
    try:
        text = render(args.version, args.sums.read_text(encoding="utf-8"), TEMPLATE.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        print(f"::error::AUR package: {e}", file=sys.stderr)
        return 1
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(text, encoding="utf-8", newline="\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
