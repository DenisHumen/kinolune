#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Licences of the Rust crates linked into libmpv through libdovi (PLAY-014).

    rust_licenses.py <cargo-metadata.json> <crates.txt> <LICENSES.txt>
    rust_licenses.py --check <crates.txt>

The first form walks `cargo metadata` (run with the target's
--filter-platform and --features capi) from the root crate along normal
dependencies only (dev and build dependencies never reach the binary), writes
one `name version licence` line per crate and concatenates their licence
files. Both forms fail (exit 1) if a crate's licence is not permissive: every
crate must offer at least one alternative (SPDX `OR`) made only of the
licences in ALLOWED. GPL/LGPL/AGPL/MPL/SSPL never pass, alone or with AND.
Pure stdlib.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

# Permissive licences acceptable inside our LGPL libmpv (notice only).
ALLOWED = {
    "MIT",
    "MIT-0",
    "Apache-2.0",
    "Apache-2.0 WITH LLVM-exception",
    "BSD-2-Clause",
    "BSD-3-Clause",
    "BSL-1.0",
    "ISC",
    "Zlib",
    "Unlicense",
    "Unicode-3.0",
    "Unicode-DFS-2016",
    "CC0-1.0",
}

MIT_TEXT = """Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""

LICENSE_FILE = re.compile(r"^(LICEN[CS]E|COPYING|UNLICENSE|NOTICE|COPYRIGHT)([-._].*)?$", re.I)


def licence_ok(expr: str) -> bool:
    """True if the SPDX expression can be satisfied with ALLOWED licences only.

    OR needs one allowed side, AND needs both; "X WITH Y" is one licence.
    The old cargo form "MIT/Apache-2.0" means OR.
    """
    toks = re.findall(r"\(|\)|[^\s()]+", expr.replace("/", " OR "))
    pos = 0

    def peek():
        return toks[pos] if pos < len(toks) else None

    def take():
        nonlocal pos
        pos += 1
        return toks[pos - 1]

    def atom() -> bool:
        t = take()
        if t == "(":
            v = disj()
            if take() != ")":
                raise ValueError(expr)
            return v
        if t in ("AND", "OR", "WITH", ")"):
            raise ValueError(expr)
        if peek() == "WITH":
            take()
            t = f"{t} WITH {take()}"
        return t in ALLOWED

    def conj() -> bool:
        v = atom()
        while peek() == "AND":
            take()
            v = atom() and v
        return v

    def disj() -> bool:
        v = conj()
        while peek() == "OR":
            take()
            v = conj() or v
        return v

    try:
        ok = disj()
        return ok and pos == len(toks)
    except (ValueError, IndexError):
        return False


def check(rows: list[tuple[str, str, str]]) -> int:
    bad = [r for r in rows if not licence_ok(r[2])]
    for name, ver, lic in bad:
        print(f"libdovi crate licence check: FAIL: {name} {ver}: '{lic}' is not permissive", file=sys.stderr)
    if not rows:
        print("libdovi crate licence check: FAIL: empty crate list", file=sys.stderr)
        return 1
    if not bad:
        print(f"libdovi crate licence check: ok: {len(rows)} crates, all permissive", file=sys.stderr)
    return 1 if bad else 0


def read_rows(path: Path) -> list[tuple[str, str, str]]:
    rows = []
    for line in path.read_text().splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        name, ver, lic = line.split(" ", 2)
        rows.append((name, ver, lic))
    return rows


def collect(meta_path: Path, crates_out: Path, licenses_out: Path) -> int:
    meta = json.loads(meta_path.read_text())
    pkgs = {p["id"]: p for p in meta["packages"]}
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    root = meta["resolve"]["root"]
    seen, todo = set(), [root]
    while todo:
        pid = todo.pop()
        if pid in seen:
            continue
        seen.add(pid)
        # Proc macros (serde_derive and its syn/quote/proc-macro2) run in the
        # compiler on the build host: nothing of them reaches the binary.
        if any("proc-macro" in t["kind"] for t in pkgs[pid]["targets"]):
            seen.discard(pid)
            continue
        for dep in nodes[pid]["deps"]:
            if any(k.get("kind") is None for k in dep["dep_kinds"]):
                todo.append(dep["pkg"])
    rows, texts = [], []
    for pid in sorted(seen, key=lambda i: (pkgs[i]["name"], pkgs[i]["version"])):
        p = pkgs[pid]
        lic = p.get("license") or ""
        rows.append((p["name"], p["version"], lic or "UNKNOWN"))
        d = Path(p["manifest_path"]).parent
        files = sorted(f for f in d.iterdir() if f.is_file() and LICENSE_FILE.match(f.name))
        if p.get("license_file"):
            lf = d / p["license_file"]
            if lf.is_file() and lf not in files:
                files.append(lf)
        texts.append(f"{'=' * 78}\n{p['name']} {p['version']} ({lic})\n{'=' * 78}\n")
        for f in files:
            texts.append(f"--- {f.name} ---\n{f.read_text(errors='replace').rstrip()}\n\n")
        if not files:
            # Some crates (e.g. crc-catalog) publish no licence file: use the
            # standard MIT text with the crate's authors, the licence we take.
            if "MIT" not in re.split(r"[\s()/]+", lic):
                print(f"libdovi crate licence: FAIL: {p['name']} {p['version']} ships no licence file", file=sys.stderr)
                return 1
            authors = ", ".join(p.get("authors") or []) or f"the {p['name']} authors"
            texts.append(f"--- MIT (no licence file in the crate; standard text) ---\n"
                         f"Copyright (c) {authors}\n\n{MIT_TEXT}\n")
    crates_out.write_text(
        "# Rust crates statically linked into libmpv through libdovi: name version licence\n"
        + "".join(f"{n} {v} {lic}\n" for n, v, lic in rows)
    )
    licenses_out.write_text(
        "Licences of the Rust crates inside libmpv (libdovi, Dolby Vision RPU parser).\n\n" + "".join(texts)
    )
    return check(rows)


def main() -> int:
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "--check":
        return check(read_rows(Path(a[1])))
    if len(a) == 3:
        return collect(Path(a[0]), Path(a[1]), Path(a[2]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
