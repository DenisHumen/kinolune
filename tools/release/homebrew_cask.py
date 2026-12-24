#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Fills the Homebrew cask from a release (PKG-008). Publishes nothing.

    homebrew_cask.py --version 0.1.0 --assets release/assets --out kinolune.rb

The checksums are computed from the two disk images and compared with
SHA256SUMS next to them, the file that gets the release signature.
"""

from __future__ import annotations

import argparse
import hashlib
import pathlib
import re
import sys

TEMPLATE = pathlib.Path(__file__).resolve().parents[2] / "packaging/homebrew/kinolune.rb.in"
ARCHS = ("arm64", "x86_64")


def sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def listed(sums: str) -> dict[str, str]:
    """SHA256SUMS: `<hash>  <name>` or `<hash> *<name>`."""
    pairs = (line.split(maxsplit=1) for line in sums.splitlines() if line.strip())
    return {name.lstrip("*").strip(): digest for digest, name in pairs}


def render(version: str, assets: pathlib.Path, template: str) -> str:
    if not re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", version):
        raise ValueError(f"not a release version: {version}")
    sums = listed((assets / "SHA256SUMS").read_text(encoding="utf-8"))
    text = template.replace("@VERSION@", version)
    for arch in ARCHS:
        name = f"kinolune-{version}-macos-{arch}.dmg"
        digest = sha256(assets / name)
        if sums.get(name) != digest:
            raise ValueError(f"{name} does not match SHA256SUMS")
        text = text.replace(f"@SHA256_{arch.upper()}@", digest)
    # The head of the template speaks about the template.
    text = re.sub(r"\A(# SPDX[^\n]*\n)(?:#[^\n]*\n)+", r"\1", text)
    if left := re.findall(r"@[A-Z0-9_]+@", text):
        raise ValueError(f"unknown placeholders: {', '.join(left)}")
    return text


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--assets", type=pathlib.Path, required=True)
    parser.add_argument("--out", type=pathlib.Path, required=True)
    args = parser.parse_args()
    try:
        text = render(args.version, args.assets, TEMPLATE.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        print(f"::error::Homebrew cask: {e}", file=sys.stderr)
        return 1
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
