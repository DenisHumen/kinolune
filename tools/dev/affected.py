#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Which tests a change touches: Rust crates and Flutter test files.

Used by tools/dev/test-affected.sh while a task is in progress, so an agent
re-runs the tests its change can break instead of the whole suite each time.
The full suite still runs once before the PR is marked ready and in CI.

    python3 tools/dev/affected.py [--base origin/main] [--json]

Changed files are `git diff --name-only <merge-base>` plus untracked files.

Rust: the workspace crates that own a changed file plus every workspace crate
that depends on them (reverse path dependencies, transitively). A change to
the root Cargo.toml, Cargo.lock, rust-toolchain or .config/ selects the whole
workspace.

Flutter: for every Flutter project (clients/flutter/app, clients/flutter/
packages/*, design/flutter/*), the test files that import a changed Dart file,
directly or through other files (import/export/part, package: and relative
URIs, across packages). A change to pubspec, dart_test.yaml, the analysis
options, test/support/ helpers used everywhere or fonts selects the whole
project; a changed .arb counts as a change of lib/l10n/l10n.dart; a changed
golden image selects the test files that name it; a change in core/crates/
also selects the *_rust_test.dart files, which call the real Rust core.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import subprocess
import sys
import tomllib
from collections import defaultdict
from pathlib import Path

ALL = "ALL"

RUST_GLOBAL = (
    "Cargo.toml",
    "rust-toolchain",
    "rust-toolchain.toml",
    ".config/",
    "deny.toml",
    "clippy.toml",
    "rustfmt.toml",
)
FLUTTER_GLOBAL_NAMES = {
    "pubspec.yaml",
    "pubspec.lock",
    "dart_test.yaml",
    "analysis_options.yaml",
    "build.yaml",
    "l10n.yaml",
    "flutter_test_config.dart",
}

# Files with at least this many imports are treated as hubs (see is_hub).
HUB_FAN_OUT = int(os.environ.get("AFFECTED_HUB_FAN_OUT", "35"))

IMPORT_RE = re.compile(r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""", re.M)


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def changed_files(base: str) -> list[str]:
    mb = git("merge-base", base, "HEAD").strip()
    out = set(git("diff", "--name-only", mb).split())
    out |= set(git("ls-files", "--others", "--exclude-standard").split())
    return sorted(out)


# ---------------------------------------------------------------- Rust


def rust_members(root: Path) -> dict[str, tuple[str, set[str]]]:
    """name -> (dir relative to root, names of workspace path deps)."""
    ws = tomllib.loads((root / "Cargo.toml").read_text())["workspace"]
    dirs: list[Path] = []
    for pat in ws.get("members", []):
        dirs += [Path(p) for p in glob.glob(str(root / pat)) if (Path(p) / "Cargo.toml").is_file()]
    by_dir: dict[str, str] = {}
    manifests: dict[str, dict] = {}
    for d in dirs:
        m = tomllib.loads((d / "Cargo.toml").read_text())
        name = m["package"]["name"]
        rel = os.path.relpath(d, root)
        by_dir[rel] = name
        manifests[name] = (rel, m)
    ws_deps = ws.get("dependencies", {})
    out: dict[str, tuple[str, set[str]]] = {}
    for name, (rel, m) in manifests.items():
        deps: set[str] = set()
        tables = [m.get(k, {}) for k in ("dependencies", "dev-dependencies", "build-dependencies")]
        for t in m.get("target", {}).values():
            tables += [t.get(k, {}) for k in ("dependencies", "dev-dependencies", "build-dependencies")]
        for t in tables:
            for dep, spec in t.items():
                real = spec.get("package", dep) if isinstance(spec, dict) else dep
                if isinstance(spec, dict) and spec.get("workspace"):
                    w = ws_deps.get(dep, {})
                    real = w.get("package", dep) if isinstance(w, dict) else dep
                if real in manifests:
                    deps.add(real)
        out[name] = (rel, deps)
    return out


def lock_packages(text: str) -> dict[str, tuple]:
    out: dict[str, tuple] = {}
    for p in tomllib.loads(text).get("package", []):
        key = p["name"] + " " + p.get("version", "")
        out[key] = (p.get("source"), p.get("checksum"), tuple(sorted(p.get("dependencies", []))))
    return out


def lock_changed_members(root: Path, base: str, members: set[str]) -> set[str] | str:
    """Workspace crates whose locked dependency tree differs from the base."""
    try:
        old = lock_packages(git("show", f"{git('merge-base', base, 'HEAD').strip()}:Cargo.lock"))
        new_text = (root / "Cargo.lock").read_text()
        new = lock_packages(new_text)
    except (subprocess.CalledProcessError, OSError, tomllib.TOMLDecodeError):
        return ALL
    changed = {k for k in old.keys() | new.keys() if old.get(k) != new.get(k)}
    # Reverse edges of the new lock: "name version" -> dependants.
    by_name: dict[str, list[str]] = defaultdict(list)
    for k in new:
        by_name[k.split(" ")[0]].append(k)
    rev: dict[str, set[str]] = defaultdict(set)
    for k, (_, _, deps) in new.items():
        for d in deps:
            parts = d.split(" ")
            targets = [f"{parts[0]} {parts[1]}"] if len(parts) > 1 else by_name.get(parts[0], [])
            for t in targets:
                rev[t].add(k)
    seen = set(changed)
    todo = list(changed)
    while todo:
        for r in rev.get(todo.pop(), ()):
            if r not in seen:
                seen.add(r)
                todo.append(r)
    return {k.split(" ")[0] for k in seen} & members


def rust_affected(root: Path, files: list[str], base: str) -> list[str] | str:
    if any(f == g or (g.endswith("/") and f.startswith(g)) for f in files for g in RUST_GLOBAL):
        return ALL
    members = rust_members(root)
    dirs = sorted(((rel, n) for n, (rel, _) in members.items()), key=lambda x: -len(x[0]))
    hit: set[str] = set()
    if "Cargo.lock" in files:
        lock = lock_changed_members(root, base, set(members))
        if lock == ALL:
            return ALL
        hit |= lock  # type: ignore[arg-type]
    for f in files:
        for rel, n in dirs:
            if f.startswith(rel + "/"):
                hit.add(n)
                break
    rdeps: dict[str, set[str]] = defaultdict(set)
    for n, (_, deps) in members.items():
        for d in deps:
            rdeps[d].add(n)
    todo = list(hit)
    while todo:
        for r in rdeps[todo.pop()]:
            if r not in hit:
                hit.add(r)
                todo.append(r)
    return sorted(hit)


# ---------------------------------------------------------------- Flutter


def flutter_projects(root: Path) -> dict[str, Path]:
    """package name -> project dir, for every pubspec under the Flutter trees."""
    out: dict[str, Path] = {}
    for pat in ("clients/flutter/app", "clients/flutter/packages/*", "design/flutter/*"):
        for d in glob.glob(str(root / pat)):
            p = Path(d) / "pubspec.yaml"
            if p.is_file():
                m = re.search(r"^name:\s*(\S+)", p.read_text(), re.M)
                if m:
                    out[m.group(1)] = Path(d)
    return out


def dart_graph(projects: dict[str, Path]) -> tuple[dict[Path, set[Path]], dict[Path, int]]:
    """(file -> files that import/export/part it, file -> number of its imports)."""
    rev: dict[Path, set[Path]] = defaultdict(set)
    fan_out: dict[Path, int] = {}
    for proj in projects.values():
        for sub in ("lib", "test", "integration_test", "tool"):
            for f in (proj / sub).rglob("*.dart") if (proj / sub).is_dir() else []:
                try:
                    src = f.read_text(errors="replace")
                except OSError:
                    continue
                uris = IMPORT_RE.findall(src)
                fan_out[f.resolve()] = len(uris)
                for uri in uris:
                    if uri.startswith("dart:"):
                        continue
                    if uri.startswith("package:"):
                        pkg, _, rest = uri[len("package:") :].partition("/")
                        if pkg not in projects:
                            continue
                        target = projects[pkg] / "lib" / rest
                    else:
                        target = f.parent / uri
                    rev[target.resolve()].add(f.resolve())
    return rev, fan_out


def is_hub(f: Path, fan_out: dict[Path, int]) -> bool:
    """A file that wires the whole app together (app.dart, routers, the
    test/support harness). Everything reaches everything through it, so the
    walk does not go through it: a test that only reaches the change via the
    app shell is left to the full run before ready."""
    return fan_out.get(f, 0) >= HUB_FAN_OUT or "/test/support/" in f.as_posix()


def flutter_affected(root: Path, files: list[str]) -> dict[str, list[str] | str]:
    projects = flutter_projects(root)
    proj_dirs = {name: d.resolve() for name, d in projects.items()}
    core_changed = any(f.startswith("core/crates/") for f in files)
    result: dict[str, set[str] | str] = {}

    def owner(p: Path) -> tuple[str, Path] | None:
        for name, d in proj_dirs.items():
            if d == p or d in p.parents:
                return name, d
        return None

    seeds: set[Path] = set()
    for f in files:
        p = (root / f).resolve()
        o = owner(p)
        if not o:
            continue
        name, d = o
        rel = p.relative_to(d)
        parts = rel.parts
        if p.name in FLUTTER_GLOBAL_NAMES or (parts and parts[0] in ("fonts", "assets")):
            result[name] = ALL
            continue
        if len(parts) >= 2 and parts[0] == "test" and parts[1] == "support":
            result[name] = ALL
            continue
        if p.suffix == ".arb":
            # Every screen reads strings; the l10n tests check all locales.
            seeds |= {t.resolve() for t in (d / "test").glob("*l10n*_test.dart")}
            seeds |= {t.resolve() for t in (d / "test").glob("text_scale*_test.dart")}
            continue
        if p.suffix == ".dart":
            seeds.add(p)
            continue
        if parts and parts[0] == "test":
            # A golden image or fixture: the tests that name it.
            for t in (d / "test").rglob("*_test.dart"):
                if p.name in t.read_text(errors="replace"):
                    seeds.add(t.resolve())

    rev, fan_out = dart_graph(projects)
    seen = set(seeds)
    todo = list(seeds)
    while todo:
        for r in rev.get(todo.pop(), ()):
            if r not in seen:
                seen.add(r)
                if not is_hub(r, fan_out):
                    todo.append(r)
    # A test named after a changed file or a reached hub
    # (lib/x/foo_bar.dart -> test/foo_bar_test.dart, foo_bar_*_test.dart).
    for sd in [*seeds, *(f for f in seen if is_hub(f, fan_out) and "/lib/" in f.as_posix())]:
        o = owner(sd)
        if o and (o[1] / "test").is_dir():
            seen |= {t.resolve() for t in (o[1] / "test").rglob(sd.stem.removesuffix("_screen") + "*_test.dart")}
    if core_changed:
        for d in proj_dirs.values():
            seen |= {t.resolve() for t in (d / "test").rglob("*_rust_test.dart")} if (d / "test").is_dir() else set()

    for f in seen:
        if not f.name.endswith("_test.dart") or not f.exists():
            continue
        o = owner(f)
        if not o:
            continue
        name, d = o
        rel = f.relative_to(d)
        if rel.parts[0] != "test":
            continue
        if result.get(name) == ALL:
            continue
        result.setdefault(name, set()).add(str(rel))  # type: ignore[union-attr]

    out: dict[str, list[str] | str] = {}
    for name, v in result.items():
        out[os.path.relpath(proj_dirs[name], root.resolve())] = v if v == ALL else sorted(v)  # type: ignore[arg-type]
    return dict(sorted(out.items()))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base", default="origin/main")
    ap.add_argument("--json", action="store_true", help="print JSON (default: a short summary)")
    ap.add_argument("files", nargs="*", help="changed files (default: from git)")
    a = ap.parse_args()
    root = Path(git("rev-parse", "--show-toplevel").strip())
    os.chdir(root)
    files = a.files or changed_files(a.base)
    res = {"changed": len(files), "rust": rust_affected(root, files, a.base), "flutter": flutter_affected(root, files)}
    if a.json:
        json.dump(res, sys.stdout, indent=1)
        print()
        return 0
    print(f"changed files: {len(files)}")
    r = res["rust"]
    print("rust crates:", "whole workspace" if r == ALL else (" ".join(r) or "none"))
    for proj, tests in res["flutter"].items():
        print(f"flutter {proj}:", "all tests" if tests == ALL else f"{len(tests)} test files")
    if not res["flutter"]:
        print("flutter: none")
    return 0


if __name__ == "__main__":
    sys.exit(main())
