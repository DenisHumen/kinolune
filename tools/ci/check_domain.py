#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Lint: `kinolune.com` appears in client code only in the constants modules.

ADR-0226 (SUB-034): addresses of our services live in one module per
language, so moving a service means changing one constant and the free,
local features provably never name our backend. This fails when a tracked
file under core/, clients/, server/ or distro/ names `kinolune.com` (any
subdomain) outside ALLOWED.

Documentation is free to name the domain: Markdown files, docs/, the ADRs
and the site are outside the scanned trees or skipped.

Usage: check_domain.py [repo root]   (default: this repository)
"""

from __future__ import annotations

import pathlib
import re
import subprocess
import sys
from collections.abc import Callable, Iterable

#: Trees of client and server code.
SCANNED = ("core/", "clients/", "server/", "distro/")

#: The constants modules and the tests that check them.
ALLOWED = frozenset(
    {
        "core/crates/pa-endpoints/src/lib.rs",
        "clients/apple/TVApp/Sources/Settings/KinoluneSite.swift",
        "clients/flutter/app/lib/endpoints.dart",
        "clients/flutter/app/test/endpoints_test.dart",
    }
)

#: Not code: documentation inside the code trees.
SKIPPED_SUFFIXES = (".md",)

PATTERN = re.compile(r"(?<![\w-])kinolune\.com(?![\w-])", re.IGNORECASE)


def in_scope(path: str) -> bool:
    return (
        path.startswith(SCANNED)
        and path not in ALLOWED
        and not path.endswith(SKIPPED_SUFFIXES)
    )


def violations(paths: Iterable[str], read: Callable[[str], str | None]) -> list[str]:
    """`path:line: text` for every mention outside ALLOWED; `read` returns
    None for files that are not text."""
    found = []
    for path in sorted(paths):
        if not in_scope(path):
            continue
        text = read(path)
        if text is None:
            continue
        for n, line in enumerate(text.splitlines(), 1):
            if PATTERN.search(line):
                found.append(f"{path}:{n}: {line.strip()[:160]}")
    return found


def tracked(root: pathlib.Path) -> list[str]:
    out = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z", "--", *SCANNED],
        check=True,
        capture_output=True,
    ).stdout
    return [p for p in out.decode("utf-8").split("\0") if p]


def reader(root: pathlib.Path) -> Callable[[str], str | None]:
    def read(path: str) -> str | None:
        try:
            data = (root / path).read_bytes()
        except OSError:
            return None  # deleted in the worktree, a broken link
        if b"\0" in data[:8192]:
            return None
        return data.decode("utf-8", errors="replace")

    return read


def main(argv: list[str]) -> int:
    root = pathlib.Path(argv[1] if len(argv) > 1 else pathlib.Path(__file__).resolve().parents[2])
    found = violations(tracked(root), reader(root))
    for f in found:
        print(f"::error::{f}")
    if found:
        print(
            "kinolune.com outside the constants modules (ADR-0226): use "
            "pa_endpoints in Rust, lib/endpoints.dart in Flutter "
            "(docs/dev/endpoints.md)",
            file=sys.stderr,
        )
        return 1
    print("kinolune.com: only in the constants modules")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
