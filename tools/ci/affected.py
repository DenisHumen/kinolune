#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Affected-only CI: does a pull request touch the inputs of a workflow?

Used by the reusable workflow .github/workflows/affected.yml (the gate job of
the heavy workflows, docs/dev/ci-affected.md). Patterns follow the GitHub
`on.<event>.paths` syntax:

- `*` matches within one path segment, `**` across segments, `?` one
  character; `!pattern` excludes; the last matching pattern wins.
- `crate:<package>` expands to the directories of that Cargo workspace
  package and of every workspace crate it depends on (normal and build
  dependencies, transitively; dev-dependencies of the named package only).
  The closure is read from the Cargo.toml files at run time, so a new path
  dependency is picked up without editing any workflow. An unknown package
  fails open: it becomes `**` (with a warning), so the suite runs.

Usage:
  affected.py match [--base REV --head REV | --files FILE]   (patterns in $PATTERNS)
  affected.py expand                                         (print expanded $PATTERNS)

`match` prints the changed files that matched and writes `run=true|false`
to $GITHUB_OUTPUT when it is set. Without --base/--files it diffs HEAD^1 and
HEAD (the merge commit GitHub checks out for a pull request).
"""

from __future__ import annotations

import argparse
import glob
import os
import pathlib
import re
import subprocess
import sys
import tomllib

ROOT = pathlib.Path(".")


def glob_to_regex(pattern: str) -> re.Pattern[str]:
    """Translate a GitHub paths pattern into a regex over repo-relative paths."""
    out = []
    i = 0
    while i < len(pattern):
        c = pattern[i]
        if pattern.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif pattern.startswith("**", i):
            out.append(".*")
            i += 2
        elif c == "*":
            out.append("[^/]*")
            i += 1
        elif c == "?":
            out.append("[^/]")
            i += 1
        elif c == "[":
            end = pattern.find("]", i + 1)
            if end == -1:
                out.append(re.escape(c))
                i += 1
            else:
                out.append(pattern[i : end + 1])
                i = end + 1
        else:
            out.append(re.escape(c))
            i += 1
    return re.compile("".join(out) + r"\Z")


def _load(path: pathlib.Path) -> dict:
    with path.open("rb") as f:
        return tomllib.load(f)


def workspace_crates(root: pathlib.Path = ROOT) -> dict[str, pathlib.Path]:
    """Package name -> crate directory (relative to root) for every member."""
    manifest = _load(root / "Cargo.toml")
    crates: dict[str, pathlib.Path] = {}
    for member in manifest.get("workspace", {}).get("members", []):
        for d in sorted(glob.glob(str(root / member))):
            toml = pathlib.Path(d) / "Cargo.toml"
            if toml.is_file():
                name = _load(toml).get("package", {}).get("name")
                if name:
                    crates[name] = pathlib.Path(os.path.relpath(d, root))
    return crates


def _dep_tables(manifest: dict, dev: bool) -> list[dict]:
    kinds = ["dependencies", "build-dependencies"] + (["dev-dependencies"] if dev else [])
    tables = [manifest.get(k, {}) for k in kinds]
    for target in manifest.get("target", {}).values():
        tables += [target.get(k, {}) for k in kinds]
    return tables


def path_deps(
    crate_dir: pathlib.Path, dev: bool, root: pathlib.Path, ws_deps: dict
) -> set[pathlib.Path]:
    """Directories (relative to root) of the path dependencies of one crate."""
    manifest = _load(root / crate_dir / "Cargo.toml")
    found: set[pathlib.Path] = set()
    for table in _dep_tables(manifest, dev):
        for name, spec in table.items():
            if not isinstance(spec, dict):
                continue
            if spec.get("workspace"):
                ws = ws_deps.get(name)
                if isinstance(ws, dict) and "path" in ws:
                    found.add(pathlib.Path(os.path.normpath(ws["path"])))
            elif "path" in spec:
                found.add(pathlib.Path(os.path.normpath(crate_dir / spec["path"])))
    return found


class UnknownPackage(LookupError):
    """A `crate:<name>` pattern names no workspace package."""


def crate_closure(package: str, root: pathlib.Path = ROOT) -> list[str]:
    crates = workspace_crates(root)
    if package not in crates:
        raise UnknownPackage(package)
    ws_deps = _load(root / "Cargo.toml").get("workspace", {}).get("dependencies", {})
    start = crates[package]
    seen = {start}
    stack = [(start, True)]
    while stack:
        crate_dir, dev = stack.pop()
        for dep in path_deps(crate_dir, dev, root, ws_deps):
            if dep not in seen and (root / dep / "Cargo.toml").is_file():
                seen.add(dep)
                stack.append((dep, False))
    return sorted(d.as_posix() for d in seen)


def expand(patterns: list[str], root: pathlib.Path = ROOT) -> list[str]:
    out = []
    for p in patterns:
        neg = p.startswith("!")
        body = p[1:] if neg else p
        if body.startswith("crate:"):
            try:
                dirs = crate_closure(body[6:], root)
            except UnknownPackage:
                # Fail open: a renamed or removed crate must not fail (or
                # silently skip) the suite; run it until the pattern is fixed.
                print(
                    f"::warning::affected.py: unknown workspace package {body[6:]!r}, "
                    "running the full suite (fix the crate: pattern)",
                    file=sys.stderr,
                )
                if not neg:
                    out.append("**")
                continue
            out += [("!" if neg else "") + d + "/**" for d in dirs]
        else:
            out.append(p)
    return out


def parse_patterns(text: str) -> list[str]:
    lines = []
    for raw in text.splitlines():
        line = raw.split(" #", 1)[0].strip()
        if line and not line.startswith("#"):
            lines.append(line.strip("\"'"))
    return lines


def matches(path: str, patterns: list[str]) -> bool:
    hit = False
    for p in patterns:
        neg = p.startswith("!")
        if glob_to_regex(p[1:] if neg else p).match(path):
            hit = not neg
    return hit


def changed_files(base: str, head: str) -> list[str]:
    out = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", base, head],
        check=True, capture_output=True, text=True,
    ).stdout
    return [l for l in out.splitlines() if l]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["match", "expand"])
    ap.add_argument("--base", default="HEAD^1")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--files", help="file with one changed path per line ('-' for stdin)")
    args = ap.parse_args(argv)

    patterns = expand(parse_patterns(os.environ.get("PATTERNS", "")))
    if args.command == "expand":
        print("\n".join(patterns))
        return 0
    if not patterns:
        print("affected.py: $PATTERNS is empty", file=sys.stderr)
        return 2

    if args.files:
        text = sys.stdin.read() if args.files == "-" else pathlib.Path(args.files).read_text()
        files = [l.strip() for l in text.splitlines() if l.strip()]
    else:
        files = changed_files(args.base, args.head)
    hits = [f for f in files if matches(f, patterns)]
    run = bool(hits)
    print(f"{len(files)} changed files, {len(hits)} affect this workflow: run={str(run).lower()}")
    for f in hits[:50]:
        print(f"  {f}")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write(f"run={str(run).lower()}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
