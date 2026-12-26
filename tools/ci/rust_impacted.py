#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Which Rust tests a pull request can break (docs/dev/ci-affected.md).

rust.yml runs this on pull requests only; push to main, the merge queue and
manual runs test the whole workspace. Stdlib only.

1. Changed files map to the workspace crates that own them (the deepest crate
   directory containing the file). Crate directories and names come from
   `cargo metadata --no-deps --format-version 1` (--metadata FILE); without it,
   or when it does not parse, from the Cargo.toml files (tools/ci/affected.py).
2. Files that a test reads from outside its own crate (`include_str!`,
   CARGO_MANIFEST_DIR/../..) map through EXTRA_INPUTS. Keep it in sync:
   tools/ci/test_rust_impacted.py fails on an unlisted cross-crate include.
3. The selection is every crate that depends on a changed crate, itself
   included (normal, build and dev dependencies, transitively): the set
   cargo-nextest's `rdeps(<crate>)` filterset matches. CI builds only those
   packages (`-p`) and runs `-E 'rdeps(a) | rdeps(b)'`.

The whole workspace is tested (fail-open) when a global input changes
(GLOBAL: the root Cargo.toml, Cargo.lock, rust-toolchain, .cargo/, .config/
(nextest.toml), rustfmt/clippy config, this tool, the quarantine tools,
rust.yml), when a changed .rs file or Cargo.toml belongs to no crate, or when
anything here fails. Other files outside the crates (the Dart half of a mixed
PR, Docker files, docs) select nothing.

Usage:
  rust_impacted.py [--base REV --head REV | --files FILE] [--metadata FILE]

Prints a summary to stderr and writes to $GITHUB_OUTPUT when set:
  full=true|false        test the whole workspace
  packages=<a b c>       the selected packages (space-separated; empty when full)
  filterset=<expr>       nextest filterset, `rdeps(x) | rdeps(y)` of the changed crates
  count=<n>              number of selected packages
  os_packages=<a b>      OS_CRATES among the selection (all of them when full)
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import traceback
from collections import defaultdict

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import affected  # noqa: E402

GLOBAL = (
    "Cargo.toml",
    "Cargo.lock",
    "rust-toolchain",
    "rust-toolchain.toml",
    ".cargo/",
    ".config/",
    "rustfmt.toml",
    ".rustfmt.toml",
    "clippy.toml",
    ".clippy.toml",
    "tools/ci/rust_impacted.py",
    "tools/ci/affected.py",
    "tools/ci/quarantine.py",
    "tools/ci/quarantine.txt",
    ".github/workflows/rust.yml",
)
# Inputs outside a crate's own directory: path pattern -> crates whose tests read it.
EXTRA_INPUTS: dict[str, tuple[str, ...]] = {
    "tools/recognition-eval/**": ("pa-recognition", "pa-scanner", "pa-eval"),
    "core/crates/pa-metadata/tests/fixtures/**": ("pa-catalog",),
    "clients/apple/TVApp/project.yml": ("pa-ffi",),
    "config/**": ("pa-remote-config",),
    "tools/remote-config/**": ("pa-remote-config",),
    "tools/hash-dataset/tests/votes.txt": ("pa-catalog",),
    "tools/qa/media/**": ("pa-trickplay", "pa-probe"),
    "docs/dev/db.md": ("pa-library",),
    "tools/ci/prebuilt.sh": ("pa-player-io",),
    # The server's web page copies the palette; a test compares them (SRV-026).
    "design/tokens/generated/web/tokens.css": ("pa-server",),
    # What Android backs up must leave out the tables of the picks (DSN-018).
    "clients/flutter/app/android/app/src/main/res/xml/**": ("pa-library",),
    # The app's own log lines pass the redactor (BUG-400).
    "clients/flutter/**": ("pa-log",),
}
# Crates rust.yml also tests on Windows and macOS (job test-os).
OS_CRATES = (
    "pa-vfs",
    "pa-secrets",
    "pa-log",
    "pa-library",
    # BUG-208: host paths, file URIs, volumes and repairs of a held database.
    "pa-storage",
    "pa-sources",
    "pa-catalog",
)
# Files that never feed a workspace test: docs, and the cargo-fuzz crate
# (outside the workspace, built by fuzz.yml).
IGNORED = re.compile(r"(\.md|LICENSE[^/]*|\.gitignore)\Z|\Acore/fuzz/")

# Unowned files of these kinds fail open (whole workspace); other unowned
# files (the Dart half of a mixed PR, Docker files) are not Rust inputs.
RUST_INPUT = re.compile(r"(\.rs|/Cargo\.toml|/build\.rs|rustfmt\.toml|clippy\.toml)\Z")

_EXTRA = [(affected.glob_to_regex(p), crates) for p, crates in EXTRA_INPUTS.items()]


class Full(Exception):
    """Test the whole workspace; the message says why."""


def crates_from_metadata(text: str, root: pathlib.Path) -> tuple[dict[str, str], dict[str, set[str]]]:
    """(name -> repo-relative dir, name -> workspace deps) from `cargo metadata`."""
    meta = json.loads(text)
    ws_root = pathlib.Path(meta["workspace_root"]).resolve()
    members = set(meta["workspace_members"])
    dirs: dict[str, str] = {}
    deps_by_path: dict[str, set[str]] = {}
    for pkg in meta["packages"]:
        if pkg["id"] not in members:
            continue
        d = pathlib.Path(pkg["manifest_path"]).resolve().parent
        dirs[pkg["name"]] = d.relative_to(ws_root).as_posix()
        deps_by_path[pkg["name"]] = {
            str(pathlib.Path(dep["path"]).resolve().relative_to(ws_root).as_posix())
            for dep in pkg.get("dependencies", [])
            if dep.get("path")
        }
    by_dir = {d: n for n, d in dirs.items()}
    deps = {n: {by_dir[p] for p in paths if p in by_dir} for n, paths in deps_by_path.items()}
    return dirs, deps


def crates_from_manifests(root: pathlib.Path) -> tuple[dict[str, str], dict[str, set[str]]]:
    """The same as crates_from_metadata, read from the Cargo.toml files."""
    by_name = affected.workspace_crates(root)
    dirs = {n: p.as_posix() for n, p in by_name.items()}
    by_dir = {d: n for n, d in dirs.items()}
    ws_deps = affected._load(root / "Cargo.toml").get("workspace", {}).get("dependencies", {})
    deps = {
        n: {by_dir[p.as_posix()] for p in affected.path_deps(pathlib.Path(d), True, root, ws_deps) if p.as_posix() in by_dir}
        for n, d in dirs.items()
    }
    return dirs, deps


def select(changed: list[str], dirs: dict[str, str], deps: dict[str, set[str]]) -> tuple[list[str], list[str]]:
    """(changed crates, selected crates = changed crates and their dependants)."""
    by_depth = sorted(dirs.items(), key=lambda kv: -kv[1].count("/"))
    hit: set[str] = set()
    for f in changed:
        if f in GLOBAL or any(g.endswith("/") and f.startswith(g) for g in GLOBAL):
            raise Full(f"{f}: global Rust input")
        owner = next((n for n, d in by_depth if f.startswith(d + "/")), None)
        extra = {c for rx, crates in _EXTRA if rx.match(f) for c in crates}
        if owner:
            hit.add(owner)
        hit |= extra & dirs.keys()
        if owner or extra or IGNORED.search(f) or not RUST_INPUT.search(f):
            continue  # owned, mapped, or not a Rust input (Dart, docs, packaging)
        raise Full(f"{f}: Rust input outside every crate")
    rdeps: dict[str, set[str]] = defaultdict(set)
    for n, ds in deps.items():
        for d in ds:
            rdeps[d].add(n)
    seen, todo = set(hit), list(hit)
    while todo:
        for r in rdeps[todo.pop()]:
            if r not in seen:
                seen.add(r)
                todo.append(r)
    return sorted(hit), sorted(seen)


def changed_files(base: str, head: str) -> list[str]:
    return affected.changed_files(base, head)


def run(root: pathlib.Path, changed: list[str], metadata: str | None) -> dict[str, object]:
    dirs = deps = None
    if metadata:
        try:
            dirs, deps = crates_from_metadata(pathlib.Path(metadata).read_text(), root)
        except (OSError, ValueError, KeyError) as e:
            print(f"::warning::rust_impacted.py: cargo metadata unusable ({e}), reading Cargo.toml", file=sys.stderr)
    if dirs is None or deps is None:
        dirs, deps = crates_from_manifests(root)
    try:
        roots, packages = select(changed, dirs, deps)
    except Full as e:
        return {"full": True, "reason": str(e), "roots": [], "packages": [], "os_packages": list(OS_CRATES)}
    return {
        "full": False,
        "reason": "",
        "roots": roots,
        "packages": packages,
        "os_packages": [c for c in OS_CRATES if c in packages],
    }


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", default="HEAD^1")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--files", help="file with one changed path per line ('-' for stdin)")
    ap.add_argument("--metadata", help="output of `cargo metadata --no-deps --format-version 1`")
    ap.add_argument("--root", default=".")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    try:
        if a.files:
            text = sys.stdin.read() if a.files == "-" else pathlib.Path(a.files).read_text()
            changed = [l.strip() for l in text.splitlines() if l.strip()]
        else:
            changed = changed_files(a.base, a.head)
        res = run(pathlib.Path(a.root), changed, a.metadata)
    except Exception:  # noqa: BLE001 - fail open
        traceback.print_exc()
        changed = []
        res = {"full": True, "reason": "rust_impacted.py error", "roots": [], "packages": [], "os_packages": list(OS_CRATES)}
    roots = res["roots"]
    filterset = " | ".join(f"rdeps({c})" for c in roots)  # type: ignore[union-attr]
    if res["full"]:
        print(f"{len(changed)} changed files; whole workspace: {res['reason']}", file=sys.stderr)
    else:
        print(
            f"{len(changed)} changed files; {len(roots)} changed crates, "  # type: ignore[arg-type]
            f"{len(res['packages'])} with dependants: {' '.join(res['packages'])}",  # type: ignore[arg-type]
            file=sys.stderr,
        )
    if a.json:
        print(json.dumps({**res, "filterset": filterset}, indent=1))
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write(f"full={str(res['full']).lower()}\n")
            fh.write(f"packages={' '.join(res['packages'])}\n")  # type: ignore[arg-type]
            fh.write(f"filterset={filterset}\n")
            fh.write(f"count={len(res['packages'])}\n")  # type: ignore[arg-type]
            fh.write(f"os_packages={' '.join(res['os_packages'])}\n")  # type: ignore[arg-type]
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
