#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Which Flutter app tests a pull request can break (docs/dev/ci-affected.md).

flutter.yml runs this on pull requests and on a push to main that changes only
the Rust core (its real-core tests). Other pushes, the nightly run and
manual runs keep the whole suite. Stdlib only, no Flutter SDK needed.

The tool builds the Dart import graph of every Flutter package in the
repository (clients/flutter/**, design/flutter/**): `import`, `export` and
`part` directives with `package:` URIs of workspace packages and relative URIs,
conditional URIs included. A test file is selected when it is changed itself
or reaches a changed file through the graph, transitively and across packages
(package barrels such as pa_player.dart included), and when it is named after
a changed file (lib/x/foo_screen.dart -> test/**/foo*_test.dart).

Hubs. The walk does not continue through the app's assembly files - the entry,
the shell and router, the service locator and the test harness
test/support/test_app.dart (HUB_PATHS), and any other app file that imports at
least HUB_FAN_OUT workspace files (today settings_screen.dart). Every whole-app
test reaches every screen through them, so without the cut the median app
file selects 165 of 201 test files; with it 67 (measured 2026-12-03). A test
that reaches a change only through a hub (it pumps the whole app with
testApp() and navigates to the changed screen without importing it) is left
to the full run after merge. A change of a HUB_PATHS file selects the full
suite; a change of a fan-out hub selects its own dependants like any file.

Files the graph does not see:

- A changed non-Dart file inside a package (golden image, fixture, native
  runner source) selects the Dart files under test/ that name it: its file
  name, or a string literal with `$var` interpolation that matches its path
  (`'goldens/shell_$name.png'`). An unnamed file under test/ or under
  assets/ falls back to the full suite. An unnamed file in a platform folder
  (android/, ios/, linux/, macos/, windows/, web/) selects nothing: the build
  smoke jobs cover it. Markdown selects nothing.
- Tests that scan lib/ with `Directory('lib')` (lint-like tests) are
  selected on any change of a Dart file under that package's lib/.
- A change of the Rust core (core/crates/**, Cargo.*) also seeds the helper
  that loads the real core library (test/support/native_library.dart).
- Any other file outside the Flutter tree selects the test files that name
  it (settings_about_test.dart reads docs/legal/privacy-policy.md).

Strings. Almost every feature adds ARB keys, so "an ARB changed" alone would
mean the full suite on nearly every PR. When every changed .arb file only
adds keys (no existing key or its @metadata changed or removed, compared with
the base revision), the change selects the l10n test files (test/l10n*_test.dart,
test/text_scale*_test.dart: they render every locale) plus, as usual, the
tests of the Dart files that use the new keys. Any other ARB change - an edited
or removed string - selects the full suite.

The FULL suite runs (fail-open) when a global input changes - see
`global_reason()`: pubspec.yaml / pubspec.lock, analysis_options.yaml,
dart_test.yaml, build.yaml, flutter_test_config.dart, l10n (ARB edits as
above, l10n.yaml, lib/l10n/*.dart), pa_core's FRB bindings and build hook, anything in pa_design or the
design fonts, the app entry, shell/router and theme (main.dart, app.dart,
lib/shell/, lib/theme/), assets, this tool, the shard and quarantine tools and
flutter.yml - or a test helper (a non-test file under test/) that at least
HELPER_FULL_FANIN test files reach, or when anything in this tool fails.

Usage:
  flutter_impacted.py [--base REV --head REV | --files FILE] [--project DIR]

Prints the selected test files (relative to --project), one per line, or
nothing. Writes to $GITHUB_OUTPUT when set:
  mode=full|some|none   count=<n>   reason=<why full>
  files=<selected files, newline-separated>   (multi-line output)
  build=true|false      the build smoke inputs changed (see BUILD_PATTERNS)
  projects=<JSON list>  Flutter projects whose `check` (format, analyze,
                        package tests) the change reaches
Exit code is 0 even on errors: an error is mode=full.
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

# Assembly files of the app (relative to the project): see "Hubs" above.
HUB_PATHS = (
    "lib/main.dart",
    "lib/app.dart",
    "lib/shell/",
    "lib/screens/routes.dart",
    "lib/services/app_services.dart",
    "test/support/test_app.dart",
)
HUB_FAN_OUT = int(os.environ.get("FLUTTER_IMPACTED_HUB_FAN_OUT", "30"))

# A test helper reached by at least this many test files counts as a global
# input. Measured 2026-12-03: test/support/test_app.dart is imported by 162 of
# 201 app test files; the next helpers by at most 8.
HELPER_FULL_FANIN = int(os.environ.get("FLUTTER_IMPACTED_HELPER_FANIN", "40"))

FLUTTER_ROOTS = ("clients/flutter", "design/flutter")
SKIP_DIRS = {".dart_tool", "build", ".git", ".idea", "node_modules", "Pods", ".gradle"}
PLATFORM_DIRS = {"android", "ios", "linux", "macos", "windows", "web"}
GLOBAL_NAMES = {
    "pubspec.yaml",
    "pubspec.lock",
    "analysis_options.yaml",
    "dart_test.yaml",
    "build.yaml",
    "l10n.yaml",
    "flutter_test_config.dart",
    "flutter_rust_bridge.yaml",
}
# Repo-relative prefixes (directories end with /) and files that select the full suite.
GLOBAL_PATHS = (
    "design/flutter/",  # pa_design: tokens, theme, cards, icons
    "design/fonts/",
    "design/scripts/fonts-fetch.mjs",
    "clients/flutter/packages/pa_core/lib/src/rust/",  # FRB bindings
    "clients/flutter/packages/pa_core/hook/",  # builds the Rust core for every test run
    "clients/flutter/app/lib/main.dart",
    "clients/flutter/app/lib/app.dart",
    "clients/flutter/app/lib/shell/",  # app shell and router
    # Keys and gamepads of every page: app.dart puts them over the whole app,
    # so its tests reach them only through the hubs (BUG-342).
    "clients/flutter/app/lib/widgets/tv_focus.dart",
    "clients/flutter/app/lib/tv_mode/",
    "clients/flutter/app/lib/theme/",
    "clients/flutter/app/lib/l10n/",
    "clients/flutter/app/assets/",
    "tools/ci/flutter_impacted.py",
    "tools/ci/flutter_shard.py",
    "tools/ci/flutter-check.sh",
    "tools/ci/flutter-test-timings.tsv",
    "tools/ci/quarantine.py",
    "tools/ci/quarantine.txt",
    ".github/workflows/flutter.yml",
)
RUST_CORE = ("core/crates/", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", ".cargo/")
NATIVE_HELPER = "test/support/native_library.dart"

# Inputs of the Linux/Android build smoke jobs and of flavors.yml's Android bundle:
# dependencies, platform runners, Gradle/CMake, the FRB/native core.
BUILD_PATTERNS = (
    "clients/flutter/**/pubspec.yaml",
    "clients/flutter/**/pubspec.lock",
    "clients/flutter/*/android/**",
    "clients/flutter/*/darwin/**",
    "clients/flutter/*/ios/**",
    "clients/flutter/*/linux/**",
    "clients/flutter/*/macos/**",
    "clients/flutter/*/windows/**",
    "clients/flutter/packages/*/android/**",
    "clients/flutter/packages/*/ios/**",
    "clients/flutter/packages/*/linux/**",
    "clients/flutter/packages/*/macos/**",
    "clients/flutter/packages/*/windows/**",
    "clients/flutter/packages/*/darwin/**",
    "clients/flutter/packages/pa_core/**",
    "**/CMakeLists.txt",
    "**/*.cmake",
    "**/*.gradle",
    "**/*.gradle.kts",
    "**/gradle.properties",
    "**/gradle-wrapper.properties",
    "packaging/app/**",
    # BUG-094: packaging/app/ios/mpv-frameworks.sh runs it for the iOS app.
    "clients/apple/MPVLGPL/scripts/**",
    # EXT-002: Runner compiles the protocol file of the watch app.
    "clients/apple/WatchApp/WatchRemoteKit/Sources/**",
    # BUG-094: the iOS build embeds libmpv from libmpv.yml and its recipes.
    ".github/workflows/libmpv.yml",
    "tools/mpv/**",
    "tools/ffmpeg/**",
    # BUG-156: the iOS build embeds libsmb2.
    "tools/libsmb2/**",
    "tools/ci/prebuilt.sh",
    "design/fonts/**",
    "design/scripts/fonts-fetch.mjs",
    "core/crates/**",
    "Cargo.toml",
    "Cargo.lock",
    "rust-toolchain.toml",
    ".github/workflows/flutter.yml",
    "tools/ci/flutter_impacted.py",
)

DIRECTIVE_RE = re.compile(r"^[ \t]*(?:import|export|part)\b(?![ \t]+of\b)[^;]*;", re.M)
URI_RE = re.compile(r"""['"]([^'"]+)['"]""")
LITERAL_RE = re.compile(r"""r?(['"])((?:(?!\1)[^\\\n]|\\.)*)\1""")
SCANS_LIB_RE = re.compile(r"""Directory\(\s*['"]lib/?['"]\s*\)""")


def glob_to_regex(pattern: str) -> re.Pattern[str]:
    """GitHub `paths` glob -> regex (same rules as tools/ci/affected.py)."""
    out, i = [], 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif pattern.startswith("**", i):
            out.append(".*")
            i += 2
        elif pattern[i] == "*":
            out.append("[^/]*")
            i += 1
        else:
            out.append(re.escape(pattern[i]))
            i += 1
    return re.compile("".join(out) + r"\Z")


BUILD_RES = [glob_to_regex(p) for p in BUILD_PATTERNS]


class Full(Exception):
    """The change needs the whole suite; the message says why."""


class Workspace:
    """Flutter packages of the repository and their Dart import graph."""

    def __init__(self, root: pathlib.Path):
        self.root = root
        self.packages: dict[str, str] = {}  # package name -> repo-relative dir
        for base in FLUTTER_ROOTS:
            for dirpath, dirnames, filenames in os.walk(root / base):
                dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("."))
                if "pubspec.yaml" in filenames:
                    text = (pathlib.Path(dirpath) / "pubspec.yaml").read_text(errors="replace")
                    m = re.search(r"^name:\s*([A-Za-z0-9_]+)", text, re.M)
                    if m:
                        self.packages[m.group(1)] = pathlib.Path(dirpath).relative_to(root).as_posix()
        # Deepest first, so a nested example/ package owns its own files.
        self.dirs = sorted(self.packages.values(), key=lambda d: (-d.count("/"), d))
        self.dart: list[str] = []
        self.text: dict[str, str] = {}
        for d in self.packages.values():
            for dirpath, dirnames, filenames in os.walk(root / d):
                dirnames[:] = sorted(x for x in dirnames if x not in SKIP_DIRS and not x.startswith("."))
                for name in filenames:
                    if name.endswith(".dart"):
                        rel = (pathlib.Path(dirpath) / name).relative_to(root).as_posix()
                        if self.owner(rel) == d:
                            self.dart.append(rel)
        self.dart.sort()
        self.rev: dict[str, set[str]] = defaultdict(set)  # file -> files that import/export/part it
        for f in self.dart:
            src = (root / f).read_text(errors="replace")
            self.text[f] = src
            for uri in self.uris(src):
                target = self.resolve(f, uri)
                if target:
                    self.rev[target].add(f)

    @staticmethod
    def uris(src: str) -> list[str]:
        out = []
        for m in DIRECTIVE_RE.finditer(src):
            out += URI_RE.findall(m.group(0))
        return out

    def owner(self, rel: str) -> str | None:
        for d in self.dirs:
            if rel == d or rel.startswith(d + "/"):
                return d
        return None

    def resolve(self, importer: str, uri: str) -> str | None:
        if uri.startswith("dart:"):
            return None
        if uri.startswith("package:"):
            pkg, _, rest = uri[len("package:") :].partition("/")
            d = self.packages.get(pkg)
            return f"{d}/lib/{rest}" if d else None
        if ":" in uri:
            return None
        return os.path.normpath(os.path.join(os.path.dirname(importer), uri)).replace(os.sep, "/")

    def fan_out(self, f: str) -> int:
        return sum(1 for u in self.uris(self.text[f]) if self.resolve(f, u))

    def hubs(self, project: str) -> tuple[set[str], set[str]]:
        """(HUB_PATHS files, fan-out hubs) of the project."""
        named, wide = set(), set()
        for f in self.dart:
            if not f.startswith(project + "/") or f.endswith("_test.dart"):
                continue
            sub = f[len(project) + 1 :]
            if any(sub == h or (h.endswith("/") and sub.startswith(h)) for h in HUB_PATHS):
                named.add(f)
            elif sub.startswith(("lib/", "test/")) and self.fan_out(f) >= HUB_FAN_OUT:
                wide.add(f)
        return named, wide

    def dependants(self, seeds: set[str], stop: set[str] = frozenset()) -> set[str]:
        """Seeds plus every file that reaches one of them (not through `stop`)."""
        seen, todo = set(seeds), list(seeds)
        while todo:
            x = todo.pop()
            if x in stop and x not in seeds:
                continue
            for r in self.rev.get(x, ()):
                if r not in seen:
                    seen.add(r)
                    todo.append(r)
        return seen

    def test_files(self, project: str) -> list[str]:
        return [f for f in self.dart if f.startswith(project + "/test/") and f.endswith("_test.dart")]

    def mentions(self, project: str, changed: str) -> set[str]:
        """Dart files under <project>/test that name a non-Dart file."""
        name = changed.rsplit("/", 1)[-1]
        hits = set()
        for f in self.dart:
            if not f.startswith(project + "/test/"):
                continue
            src = self.text[f]
            if name in src:
                hits.add(f)
                continue
            rel_to_test = os.path.relpath(changed, os.path.dirname(f)).replace(os.sep, "/")
            for _, lit in LITERAL_RE.findall(src):
                if "$" not in lit or "." not in lit:
                    continue
                rx = "".join(
                    "[^/]*" if part.startswith("$") else re.escape(part)
                    for part in re.split(r"(\$\{[^}]*\}|\$[A-Za-z_]\w*)", lit)
                )
                if re.fullmatch(rx, rel_to_test) or re.fullmatch(r"(?:.*/)?" + rx, changed):
                    hits.add(f)
                    break
        return hits


def arb_only_adds(path: str, root: pathlib.Path, base_text) -> bool:
    """True when the ARB file at `path` only gained keys since the base revision."""
    if base_text is None:
        return False
    old_src = base_text(path)
    if old_src is None:  # a new locale file
        return False
    try:
        old = json.loads(old_src)
        new = json.loads((root / path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return all(k in new and new[k] == v for k, v in old.items() if k != "@@last_modified")


def global_reason(path: str, ws: Workspace) -> str | None:
    name = path.rsplit("/", 1)[-1]
    if ws.owner(path) and name in GLOBAL_NAMES:
        return f"{path}: package configuration"
    for g in GLOBAL_PATHS:
        if path == g or (g.endswith("/") and path.startswith(g)):
            return f"{path}: global input"
    return None


def select(ws: Workspace, changed: list[str], project: str, base_text=None) -> tuple[str, list[str], str]:
    """(mode, test files relative to project, reason for full).

    base_text(path) returns a file's text at the base revision (None if absent);
    without it every ARB change selects the full suite."""
    tests = set(ws.test_files(project))
    named_hubs, wide_hubs = ws.hubs(project)
    hubs = named_hubs | wide_hubs
    seeds: set[str] = set()
    for path in changed:
        if path.endswith(".arb"):
            if not os.path.exists(ws.root / path) or not arb_only_adds(path, ws.root, base_text):
                raise Full(f"{path}: l10n strings edited or removed")
            seeds |= {
                t for t in tests
                if t.rsplit("/", 1)[-1].startswith(("l10n", "text_scale"))
            }
            continue
        reason = global_reason(path, ws)
        if reason:
            raise Full(reason)
        if path in named_hubs:
            raise Full(f"{path}: app assembly file (hub)")
        if path.startswith(RUST_CORE) or path in RUST_CORE:
            seeds.add(f"{project}/{NATIVE_HELPER}")
            continue
        own = ws.owner(path)
        if own is None:
            # Outside the Flutter tree: only tests that read it by name
            # (settings_about_test.dart reads docs/legal/privacy-policy.md).
            name = path.rsplit("/", 1)[-1]
            seeds |= {
                f for f in ws.dart
                if f.startswith(project + "/test/") and name in ws.text[f]
            }
            continue
        sub = path[len(own) + 1 :]
        top = sub.split("/", 1)[0]
        if path.endswith(".dart"):
            seeds.add(path)
            if top == "lib":
                seeds |= {
                    f for f in ws.dart
                    if f.startswith(own + "/test/") and SCANS_LIB_RE.search(ws.text[f])
                }
            continue
        if path.endswith(".md"):
            continue
        named = ws.mentions(project, path) if own == project else set()
        if named:
            seeds |= named
        elif top in PLATFORM_DIRS:
            continue
        elif own == project and top in ("test", "assets"):
            raise Full(f"{path}: no test names it")
        elif own != project and top in ("lib", "assets", "fonts"):
            raise Full(f"{path}: package asset of {own}")
        # Anything else (tool/, perf/, integration_test/ data, README, LICENSE) is
        # not an input of the unit tests.

    # A changed helper that most tests reach = the whole suite.
    for s in sorted(seeds):
        if s.startswith(project + "/test/") and not s.endswith("_test.dart") and os.path.exists(ws.root / s):
            fanin = len(ws.dependants({s}) & tests)
            if fanin >= HELPER_FULL_FANIN:
                raise Full(f"{s}: test helper reached by {fanin} test files (>= {HELPER_FULL_FANIN})")

    hit = ws.dependants(seeds, hubs) & tests
    # Tests named after a changed file: lib/a/foo_screen.dart -> test/**/foo*_test.dart.
    for s in seeds:
        if s.startswith(project + "/") and not s.endswith("_test.dart"):
            stem = s.rsplit("/", 1)[-1][: -len(".dart")].removesuffix("_screen")
            if len(stem) >= 4:
                hit |= {t for t in tests if t.rsplit("/", 1)[-1].startswith(stem)}
    files = sorted(f[len(project) + 1 :] for f in hit if os.path.exists(ws.root / f))
    return ("some" if files else "none"), files, ""


def impacted_projects(ws: Workspace, changed: list[str], full: bool) -> list[str]:
    """Flutter projects whose check (format, analyze, own tests) the change reaches."""
    every = sorted(d for d in ws.packages.values() if "/example" not in d and "/media_kit_video" not in d)
    if full:
        return every
    hit: set[str] = set()
    seeds: set[str] = set()
    for path in changed:
        own = ws.owner(path)
        if own is None:
            continue
        hit.add(own)
        if path.endswith(".dart"):
            seeds.add(path)
        elif path.rsplit("/", 1)[-1] in ("pubspec.yaml", "pubspec.lock"):
            seeds |= {f for f in ws.dart if f.startswith(own + "/lib/")}
    hit |= {ws.owner(f) for f in ws.dependants(seeds)} - {None}  # type: ignore[arg-type]
    out = set()
    for d in hit:
        # An example/ package is checked with its parent.
        while d not in every and "/" in d:
            d = d.rsplit("/", 1)[0]
        if d in every:
            out.add(d)
    return sorted(out)


def changed_files(base: str, head: str) -> list[str]:
    out = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", base, head],
        check=True, capture_output=True, text=True,
    ).stdout
    return [l for l in out.splitlines() if l]


def write_output(values: dict[str, str]) -> None:
    out = os.environ.get("GITHUB_OUTPUT")
    if not out:
        return
    with open(out, "a", encoding="utf-8") as fh:
        for k, v in values.items():
            if "\n" in v or k == "files":
                fh.write(f"{k}<<EOF_FLUTTER_IMPACTED\n{v}\nEOF_FLUTTER_IMPACTED\n")
            else:
                fh.write(f"{k}={v}\n")


def git_base_reader(base: str, root: pathlib.Path):
    def read(path: str) -> str | None:
        r = subprocess.run(["git", "-C", str(root), "show", f"{base}:{path}"], capture_output=True, text=True)
        return r.stdout if r.returncode == 0 else None
    return read


def run(root: pathlib.Path, changed: list[str], project: str, base_text=None) -> dict[str, object]:
    ws = Workspace(root)
    build = any(rx.match(f) for f in changed for rx in BUILD_RES)
    try:
        mode, files, reason = select(ws, changed, project, base_text)
    except Full as e:
        mode, files, reason = "full", [], str(e)
    projects = impacted_projects(ws, changed, mode == "full")
    return {"mode": mode, "files": files, "reason": reason, "build": build, "projects": projects}


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", default="HEAD^1")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--files", help="file with one changed path per line ('-' for stdin)")
    ap.add_argument("--project", default="clients/flutter/app")
    ap.add_argument("--root", default=".")
    ap.add_argument("--json", action="store_true", help="print the whole result as JSON")
    a = ap.parse_args(argv)
    root = pathlib.Path(a.root)
    try:
        if a.files:
            text = sys.stdin.read() if a.files == "-" else pathlib.Path(a.files).read_text()
            changed = [l.strip() for l in text.splitlines() if l.strip()]
        else:
            changed = changed_files(a.base, a.head)
        res = run(root, changed, a.project, git_base_reader(a.base, root))
    except Exception:  # noqa: BLE001 - fail open: any error runs everything
        traceback.print_exc()
        print("::warning::flutter_impacted.py failed: running the full suite", file=sys.stderr)
        changed = []
        res = {"mode": "full", "files": [], "reason": "flutter_impacted.py error", "build": True, "projects": []}
    files = res["files"]
    summary = {
        "full": f"full suite: {res['reason']}",
        "some": f"{len(files)} impacted test files",
        "none": "no impacted tests",
    }[res["mode"]]  # type: ignore[index]
    print(f"{len(changed)} changed files; {summary}; build smoke: {str(res['build']).lower()}", file=sys.stderr)
    if a.json:
        print(json.dumps(res, indent=1))
    else:
        print("\n".join(files))  # type: ignore[arg-type]
    write_output({
        "mode": str(res["mode"]),
        "count": str(len(files)),  # type: ignore[arg-type]
        "reason": str(res["reason"]).replace("\n", " "),
        "build": str(res["build"]).lower(),
        "projects": json.dumps(res["projects"]),
        "summary": summary,
        "files": "\n".join(files),  # type: ignore[arg-type]
    })
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
