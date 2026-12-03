#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Affected-only CI: does a pull request touch the inputs of a workflow?

Pull requests start a workflow only when they change one of its inputs: the
native `on.pull_request.paths` filter (docs/dev/ci-affected.md). This tool
keeps those filters right and answers the same question for a job inside a
workflow (flavors.yml). Patterns follow the GitHub `on.<event>.paths` syntax:

- `*` matches within one path segment, `**` across segments, `?` one
  character; `!pattern` excludes; the last matching pattern wins.
- `crate:<package>` expands to the directories of that Cargo workspace
  package and of every workspace crate it depends on (normal and build
  dependencies, transitively; dev-dependencies of the named package only).
  The closure is read from the Cargo.toml files at run time, so a new path
  dependency is picked up without editing any workflow. An unknown package
  fails open: it becomes `**` (with a warning), so the suite runs.

GitHub's filter has no `crate:`. A workflow lists the closure instead, between
generated marker comments, and `sync-paths` rewrites it from Cargo.toml:

      paths:
        # BEGIN crate:pa-ffi (tools/ci/affected.py sync-paths)
        - "core/crates/pa-ffi/**"
        ...
        # END crate:pa-ffi

`sync-paths --check` (workflow-lint.yml, on every Cargo.toml change) fails
when a block is stale, e.g. after a new path dependency.

Usage:
  affected.py match [--base REV --head REV | --files FILE]   (patterns in $PATTERNS)
  affected.py expand                                         (print expanded $PATTERNS)
  affected.py sync-paths [--check] [WORKFLOW.yml ...]        (default: .github/workflows/*.yml)
  affected.py large-pr --ran FILE                            (hygiene.yml: PRs over 300 files)

`large-pr` covers GitHub's limit: the paths filter sees only the first 300
changed files. For a bigger PR it lists every workflow whose pull_request
paths the PR touches but that has no run for the PR head (`--ran`), and fails.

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


BLOCK_RE = re.compile(
    r"^(?P<indent>[ \t]*)# BEGIN crate:(?P<pkg>[\w-]+)(?P<note>[^\n]*)\n"
    r"(?P<body>(?:.*\n)*?)"
    r"(?P=indent)# END crate:(?P=pkg)[ \t]*$",
    re.M,
)


def sync_text(text: str, root: pathlib.Path = ROOT) -> str:
    """The workflow text with every `crate:` block regenerated."""

    def block(m: re.Match[str]) -> str:
        indent, pkg = m.group("indent"), m.group("pkg")
        try:
            dirs = crate_closure(pkg, root)
            lines = [f'{indent}- "{d}/**"' for d in dirs]
        except UnknownPackage:
            lines = [f'{indent}- "**"  # unknown package {pkg}: fix the marker']
        return "\n".join(
            [f"{indent}# BEGIN crate:{pkg}{m.group('note')}", *lines, f"{indent}# END crate:{pkg}"]
        )

    return BLOCK_RE.sub(block, text)


def sync_paths(files: list[pathlib.Path], check: bool, root: pathlib.Path = ROOT) -> int:
    stale = []
    for f in files:
        old = f.read_text()
        new = sync_text(old, root)
        if new != old:
            stale.append(f)
            if not check:
                f.write_text(new)
    for f in stale:
        verb = "stale crate: paths block" if check else "updated"
        print(f"{'::error::' if check else ''}{f}: {verb}", file=sys.stderr)
    if check and stale:
        print("run: python3 tools/ci/affected.py sync-paths", file=sys.stderr)
        return 1
    return 0


def pr_paths(text: str) -> list[str] | None:
    """`on.pull_request.paths` of a workflow (block or inline list), comments
    dropped; None when the workflow has no pull_request paths filter."""
    lines = text.splitlines()
    if "on:" not in lines:
        return None
    on = lines.index("on:")
    pr = next((i for i in range(on, len(lines)) if lines[i] == "  pull_request:"), None)
    if pr is None:
        return None
    for i in range(pr + 1, len(lines)):
        line = lines[i]
        if line.strip() and not line.startswith("    "):
            break
        if line.startswith("    paths: ["):
            return [p.strip().strip("\"'") for p in line.split("[", 1)[1].rstrip("]").split(",")]
        if line == "    paths:":
            out = []
            for item in lines[i + 1 :]:
                if item.strip().startswith("#"):
                    continue
                if not item.startswith("      - "):
                    break
                out.append(item.strip()[2:].split(" #", 1)[0].strip().strip("\"'"))
            return out
    return None


# GitHub's `paths` filter looks at the first 300 changed files only: a bigger
# diff may skip a workflow whose inputs come later in the list.
PATHS_FILTER_LIMIT = 300


def not_started(
    files: list[str], ran: set[str], workflows: list[pathlib.Path], limit: int = PATHS_FILTER_LIMIT
) -> list[str]:
    """Workflows a PR touches (by their pull_request paths) that have no run,
    checked only when the diff is over GitHub's paths-filter limit."""
    if len(files) <= limit:
        return []
    missing = []
    for wf in workflows:
        pats = pr_paths(wf.read_text())
        rel = f".github/workflows/{wf.name}"
        if pats and rel not in ran and any(matches(f, pats) for f in files):
            missing.append(rel)
    return missing


def changed_files(base: str, head: str) -> list[str]:
    out = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", base, head],
        check=True, capture_output=True, text=True,
    ).stdout
    return [l for l in out.splitlines() if l]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["match", "expand", "sync-paths", "large-pr"])
    ap.add_argument("--base", default="HEAD^1")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--files", help="file with one changed path per line ('-' for stdin)")
    ap.add_argument("--check", action="store_true", help="sync-paths: only report stale blocks")
    ap.add_argument("--ran", help="large-pr: file with the workflow paths that have a run for the PR head")
    ap.add_argument("workflows", nargs="*", help="sync-paths: workflow files")
    args = ap.parse_args(argv)

    if args.command == "sync-paths":
        files = [pathlib.Path(w) for w in args.workflows] or sorted(
            (ROOT / ".github/workflows").glob("*.y*ml")
        )
        return sync_paths(files, args.check)

    if args.command == "large-pr":
        files = changed_files(args.base, args.head)
        ran = set(pathlib.Path(args.ran).read_text().split()) if args.ran else set()
        workflows = sorted((ROOT / ".github/workflows").glob("*.y*ml"))
        missing = not_started(files, ran, workflows)
        print(f"{len(files)} changed files (paths filter limit {PATHS_FILTER_LIMIT})")
        for wf in missing:
            print(f"::error::{wf}: this PR changes its inputs, but GitHub's paths filter "
                  f"saw only the first {PATHS_FILTER_LIMIT} files and did not start it. "
                  f"Start it by hand (gh workflow run {pathlib.Path(wf).name} --ref <branch>, "
                  f"if it has workflow_dispatch) or split the PR", file=sys.stderr)
        return 1 if missing else 0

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
