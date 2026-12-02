# SPDX-License-Identifier: MPL-2.0
"""Licence audit of dependencies and assets (LEGAL-009).

One tool for every licence question the CI and the release ask:

    check     policy gate: fails on a dependency or asset the policy does not
              allow (Rust crates, Dart/Flutter packages, native libraries,
              assets). Runs in CI on every PR (.github/workflows/legal.yml).
    report    writes the generated table docs/legal/dependency-licences.md.
    notices   writes the third-party notices of the Rust crates compiled into
              the apps (licence texts from the crate sources) and the
              dependency table into a directory; release-app.yml runs it for
              every release (kinolune-<version>-licenses.tar.gz).
    pub-scan  fills tools/legal/pub-licences.toml from the LICENSE files in the
              pub cache (run after `flutter pub get` when a package is added).

Usage:
    python3 tools/legal/licence_audit.py check [--metadata FILE]
    python3 tools/legal/licence_audit.py report [--out FILE] [--metadata FILE]
    python3 tools/legal/licence_audit.py notices OUT_DIR [--metadata FILE]
    python3 tools/legal/licence_audit.py pub-scan [--pub-cache DIR] [--refresh]

`--metadata FILE` reads a saved `cargo metadata --format-version 1
--all-features` instead of running cargo. The policy lives in
tools/legal/policy.toml and .cargo/deny.toml (Rust allow-list, cargo-deny);
the narrative and the asset checklist in docs/legal/licence-audit.md.

Standard library only (Python >= 3.11). Exit code 1 when the policy fails.
"""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
POLICY = ROOT / "tools" / "legal" / "policy.toml"
PUB_MAP = ROOT / "tools" / "legal" / "pub-licences.toml"
DENY = ROOT / ".cargo" / "deny.toml"
REPORT = ROOT / "docs" / "legal" / "dependency-licences.md"
#: Split so that `reuse lint` does not read the generated headers as ours.
SPDX_TAG = "SPDX-" "License-Identifier"

#: Workspace crates whose code ships inside the apps / the server.
CLIENT_ROOTS = ("pa-frb", "pa-ffi")
SERVER_ROOTS = ("pa-server",)

# --- SPDX expressions ---------------------------------------------------------

_TOKEN = re.compile(r"\(|\)|[A-Za-z0-9.\-+:]+")


def normalize_expr(expr: str) -> str:
    """Turn the old crates.io `MIT/Apache-2.0` style into an SPDX expression."""
    expr = re.sub(r"\s*/\s*", " OR ", expr.strip())
    return re.sub(r"\s+", " ", expr)


def satisfiable(expr: str, allowed: set[str]) -> bool:
    """True when the SPDX expression can be met using only `allowed` ids.

    `X WITH exc` is allowed when the whole string or the base licence is
    allowed (an exception only adds permissions). `X+` counts as `X`.
    """
    tokens = _TOKEN.findall(normalize_expr(expr))
    pos = 0

    def peek() -> str | None:
        return tokens[pos] if pos < len(tokens) else None

    def take() -> str:
        nonlocal pos
        if pos >= len(tokens):
            raise ValueError(f"unexpected end of licence expression: {expr!r}")
        pos += 1
        return tokens[pos - 1]

    def factor() -> bool:
        tok = take()
        if tok == "(":
            value = disjunction()
            if take() != ")":
                raise ValueError(f"unbalanced licence expression: {expr!r}")
            return value
        lic = tok.rstrip("+")
        if peek() == "WITH":
            take()
            exc = take()
            return f"{lic} WITH {exc}" in allowed or lic in allowed
        return lic in allowed

    def conjunction() -> bool:
        value = factor()
        while peek() == "AND":
            take()
            value = factor() and value
        return value

    def disjunction() -> bool:
        value = conjunction()
        while peek() == "OR":
            take()
            value = conjunction() or value
        return value

    if not tokens:
        return False
    result = disjunction()
    if pos != len(tokens):
        raise ValueError(f"trailing tokens in licence expression: {expr!r}")
    return result


# --- Licence text detection (pub packages, crates without `license`) ----------

_DETECT = (
    ("AGPL-3.0", re.compile(r"GNU AFFERO GENERAL PUBLIC LICENSE", re.I)),
    ("LGPL", re.compile(r"GNU LESSER GENERAL PUBLIC LICENSE|GNU LIBRARY GENERAL PUBLIC", re.I)),
    ("GPL", re.compile(r"GNU GENERAL PUBLIC LICENSE", re.I)),
    ("MPL-2.0", re.compile(r"Mozilla Public License,? (Version|v\.) ?2\.0", re.I)),
    ("Apache-2.0", re.compile(r"Apache License,?\s+Version 2\.0", re.I)),
    ("MIT", re.compile(r"Permission is hereby granted, free of charge", re.I)),
    ("ISC", re.compile(r"Permission to use, copy, modify, and(/or)? distribute this software", re.I)),
    ("Zlib", re.compile(r"altered source versions must be plainly marked", re.I)),
    ("Unlicense", re.compile(r"unlicense\.org", re.I)),
    ("BSD", re.compile(r"Redistribution and use in source and binary forms", re.I)),
)


def detect_licence(text: str) -> str:
    """Best-effort SPDX id(s) of a licence file; `UNKNOWN` when unsure."""
    found: list[str] = []
    for spdx, rx in _DETECT:
        if not rx.search(text):
            continue
        if spdx == "BSD":
            spdx = "BSD-3-Clause" if re.search(r"endorse or promote|Neither the name", text, re.I) else "BSD-2-Clause"
        elif spdx == "LGPL":
            spdx = "LGPL-3.0" if re.search(r"Version 3", text) else "LGPL-2.1"
        elif spdx == "GPL":
            if "LGPL-2.1" in found or "LGPL-3.0" in found or "AGPL-3.0" in found:
                continue  # the LGPL/AGPL text mentions the GPL
            spdx = "GPL-3.0" if re.search(r"Version 3", text) else "GPL-2.0"
        if spdx not in found:
            found.append(spdx)
    if "MPL-2.0" in found:
        # MPL-2.0 §1.12 names the GNU licences as "Secondary Licenses".
        found = [f for f in found if "GPL" not in f]
    if not found:
        return "UNKNOWN"
    return " AND ".join(found)


# --- Rust crates --------------------------------------------------------------


@dataclass
class Crate:
    name: str
    version: str
    license: str
    repository: str
    manifest_dir: Path
    group: str = "tools"
    licence_files: list[Path] = field(default_factory=list)


def cargo_metadata(path: str | None) -> dict:
    if path:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    cmd = ["cargo", "metadata", "--format-version", "1", "--locked", "--all-features"]
    out = subprocess.run(cmd, cwd=ROOT, check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def _reachable(nodes: dict[str, list[str]], roots: list[str]) -> set[str]:
    seen: set[str] = set()
    stack = list(roots)
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        stack.extend(nodes.get(cur, ()))
    return seen


def rust_crates(meta: dict) -> list[Crate]:
    """Every third-party crate of the workspace, grouped by where it ships.

    `client` — normal (non-dev, non-build) dependencies of pa-frb / pa-ffi,
    compiled into the apps; `server` — of pa-server (and not in a client);
    `tools` — the rest (dev, build and tool-only dependencies).
    """
    members = set(meta["workspace_members"])
    by_id = {p["id"]: p for p in meta["packages"]}
    normal: dict[str, list[str]] = {}
    for node in (meta.get("resolve") or {}).get("nodes", []):
        normal[node["id"]] = [
            d["pkg"]
            for d in node.get("deps", [])
            if any(k.get("kind") is None for k in d.get("dep_kinds", []))
        ]
    names = {by_id[i]["name"]: i for i in members}
    client = _reachable(normal, [names[n] for n in CLIENT_ROOTS if n in names])
    server = _reachable(normal, [names[n] for n in SERVER_ROOTS if n in names])
    crates = []
    for pid, pkg in by_id.items():
        if pid in members:
            continue
        mdir = Path(pkg["manifest_path"]).parent
        lic = pkg.get("license") or ""
        if not lic and pkg.get("license_file"):
            lf = mdir / pkg["license_file"]
            lic = detect_licence(lf.read_text(encoding="utf-8", errors="replace")) if lf.is_file() else "UNKNOWN"
            lic = f"{lic} (license-file)"
        group = "client" if pid in client else "server" if pid in server else "tools"
        crates.append(
            Crate(pkg["name"], pkg["version"], normalize_expr(lic) if lic else "UNKNOWN",
                  pkg.get("repository") or "", mdir, group)
        )
    crates.sort(key=lambda c: (c.name, c.version))
    return crates


def deny_policy() -> tuple[set[str], dict[str, set[str]]]:
    deny = tomllib.loads(DENY.read_text(encoding="utf-8"))
    lic = deny.get("licenses", {})
    exceptions: dict[str, set[str]] = {}
    for exc in lic.get("exceptions", []):
        exceptions.setdefault(exc["crate"], set()).update(exc["allow"])
    return set(lic.get("allow", [])), exceptions


def check_rust(crates: list[Crate]) -> list[str]:
    allowed, exceptions = deny_policy()
    errors = []
    for c in crates:
        expr = c.license.replace(" (license-file)", "")
        try:
            ok = satisfiable(expr, allowed | exceptions.get(c.name, set()))
        except ValueError as exc:
            ok, expr = False, f"{expr} ({exc})"
        if not ok:
            errors.append(f"rust: {c.name} {c.version} [{c.group}] — licence {expr!r} is not allowed (.cargo/deny.toml)")
    return errors


# --- Dart / Flutter packages --------------------------------------------------


@dataclass
class PubPackage:
    name: str
    version: str
    source: str
    dependency: str
    lockfiles: list[str] = field(default_factory=list)


_LOCK_ENTRY = re.compile(r"^  ([A-Za-z0-9_]+):\n((?:    .*\n?)+)", re.M)


def pub_lockfiles() -> list[Path]:
    out = subprocess.run(["git", "ls-files", "*pubspec.lock"], cwd=ROOT, capture_output=True, text=True)
    files = [ROOT / f for f in out.stdout.split()] if out.returncode == 0 else []
    return sorted(f for f in files if f.is_file())


def pub_packages(lockfiles: list[Path] | None = None) -> list[PubPackage]:
    pkgs: dict[tuple[str, str], PubPackage] = {}
    for lock in pub_lockfiles() if lockfiles is None else lockfiles:
        rel = lock.relative_to(ROOT).as_posix() if lock.is_relative_to(ROOT) else lock.name
        for name, body in _LOCK_ENTRY.findall(lock.read_text(encoding="utf-8")):
            source = re.search(r"source: (\S+)", body)
            dep = re.search(r'dependency: "?([^"\n]+)', body)
            ver = re.search(r'version: "([^"]+)"', body)
            key = (name, ver.group(1) if ver else "")
            pkg = pkgs.setdefault(
                key,
                PubPackage(name, key[1], source.group(1) if source else "?", dep.group(1) if dep else "?"),
            )
            if rel not in pkg.lockfiles:
                pkg.lockfiles.append(rel)
            if dep and "dev" not in dep.group(1) and "dev" in pkg.dependency:
                pkg.dependency = dep.group(1)
    return sorted(pkgs.values(), key=lambda p: (p.name, p.version))


def pub_map() -> dict[str, str]:
    if not PUB_MAP.is_file():
        return {}
    return dict(tomllib.loads(PUB_MAP.read_text(encoding="utf-8")).get("packages", {}))


def check_pub(packages: list[PubPackage], policy: dict, mapping: dict[str, str]) -> list[str]:
    allowed = set(policy["pub"]["allow"])
    errors = []
    for p in packages:
        if p.source != "hosted":
            continue  # sdk (Flutter, BSD-3-Clause) and our path packages (MPL-2.0)
        lic = mapping.get(p.name)
        if lic is None:
            errors.append(
                f"pub: {p.name} {p.version} has no licence in tools/legal/pub-licences.toml "
                "(run `licence_audit.py pub-scan` after `flutter pub get`, then review)"
            )
        elif not satisfiable(lic, allowed):
            errors.append(f"pub: {p.name} {p.version} — licence {lic!r} is not allowed (tools/legal/policy.toml)")
    return errors


def pub_scan(pub_cache: Path, refresh: bool) -> int:
    mapping = {} if refresh else pub_map()
    missing = []
    for p in pub_packages():
        if p.source != "hosted" or (p.name in mapping and not refresh):
            continue
        pdir = pub_cache / "hosted" / "pub.dev" / f"{p.name}-{p.version}"
        files = sorted(pdir.glob("LICEN[CS]E*")) + sorted(pdir.glob("COPYING*"))
        if not files:
            missing.append(f"{p.name}-{p.version}")
            continue
        text = "\n".join(f.read_text(encoding="utf-8", errors="replace") for f in files)
        mapping[p.name] = detect_licence(text)
    lines = [
        f"# {SPDX_TAG}: MPL-2.0",
        "#",
        "# Licence of every hosted Dart/Flutter package in the pubspec.lock files",
        "# (LEGAL-009). Filled by `python3 tools/legal/licence_audit.py pub-scan`",
        "# from the LICENSE files in the pub cache and reviewed by hand; the CI gate",
        "# (`licence_audit.py check`) fails on a package missing here or on a",
        "# licence that tools/legal/policy.toml does not allow.",
        "",
        "[packages]",
    ]
    lines += [f'{k} = "{v}"' for k, v in sorted(mapping.items())]
    PUB_MAP.write_text("\n".join(lines) + "\n", encoding="utf-8")
    for m in missing:
        print(f"pub-scan: no licence file for {m} in {pub_cache} (run flutter pub get)", file=sys.stderr)
    print(f"pub-scan: {len(mapping)} packages in {PUB_MAP.relative_to(ROOT)}")
    return 1 if missing else 0


# --- Native libraries ---------------------------------------------------------


@dataclass
class Native:
    name: str
    version: str
    license: str
    origin: str
    ships: str


def native_components(policy: dict) -> list[Native]:
    comps = []
    for recipe in policy["native"]["recipes"]:
        text = (ROOT / recipe["path"]).read_text(encoding="utf-8")
        values = dict(re.findall(r'^([A-Z0-9_]+)="?([^"\n#]*?)"?\s*(?:#.*)?$', text, re.M))
        for key, lic in values.items():
            if not key.endswith("_LICENSE"):
                continue
            pkg = key[: -len("_LICENSE")]
            comps.append(
                Native(pkg.lower().replace("_", "-"), values.get(f"{pkg}_VERSION", "?")[:12], lic,
                       recipe["path"], recipe["ships"])
            )
    for extra in policy["native"].get("extra", []):
        comps.append(Native(extra["name"], extra.get("version", "—"), extra["license"],
                            extra.get("origin", "—"), extra["ships"]))
    return comps


def check_native(comps: list[Native], policy: dict) -> list[str]:
    forbidden = [re.compile(p) for p in policy["native"]["forbidden"]]
    return [
        f"native: {c.name} ({c.origin}) — licence {c.license!r} matches forbidden pattern {rx.pattern!r}"
        for c in comps
        for rx in forbidden
        if rx.search(c.license)
    ]


# --- Swift packages -----------------------------------------------------------

_SWIFT_REMOTE = re.compile(r'\.package\s*\((?:[^()]|\([^()]*\))*?url:\s*"([^"]+)"', re.S)


def check_swiftpm(files: list[str], policy: dict) -> list[str]:
    allowed = {e["url"] for e in policy.get("swiftpm", {}).get("allowed_remote", [])}
    errors = []
    for f in files:
        if not f.endswith("Package.swift"):
            continue
        for url in _SWIFT_REMOTE.findall((ROOT / f).read_text(encoding="utf-8")):
            if url not in allowed:
                errors.append(f"swiftpm: {f} depends on {url} — add it with its licence to [swiftpm] "
                              "allowed_remote in tools/legal/policy.toml after review")
    return errors


# --- Assets -------------------------------------------------------------------


def git_files() -> list[str]:
    out = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, text=True, check=True)
    return [f for f in out.stdout.split("\0") if f]


def check_assets(files: list[str], policy: dict) -> list[str]:
    a = policy["assets"]
    errors = []
    names = [re.compile(p) for p in a["forbidden_names"]]
    brands = re.compile(a["brand_names"])
    exts = tuple(a["asset_extensions"])
    for f in files:
        if not f.lower().endswith(exts):
            continue
        base = f.rsplit("/", 1)[-1]
        for rx in names:
            if rx.search(base):
                errors.append(f"assets: {f} — file name matches forbidden pattern {rx.pattern!r}")
        if f.lower().endswith(tuple(a["font_extensions"])):
            errors.append(f"assets: {f} — font files are not committed (design/fonts/fonts.lock.json fetches them)")
        shipped = any(fnmatch.fnmatch(f, d + "*") for d in a["shipped_asset_dirs"])
        if shipped and brands.search(base) and f not in a.get("brand_allowed", []):
            errors.append(
                f"assets: {f} — looks like a third-party brand asset; official files only, with a guidelines "
                "link in design/LICENSES.md, then list it in brand_allowed (tools/legal/policy.toml)"
            )
    reuse = tomllib.loads((ROOT / "REUSE.toml").read_text(encoding="utf-8"))
    ref_dirs = tuple(a["reference_only_dirs"])
    for ann in reuse.get("annotations", []):
        if ann.get("SPDX-License-Identifier") != "LicenseRef-Reference-Only":
            continue
        paths = ann["path"] if isinstance(ann["path"], list) else [ann["path"]]
        for p in paths:
            if not p.startswith(ref_dirs):
                errors.append(f"assets: REUSE.toml marks {p} LicenseRef-Reference-Only outside {', '.join(ref_dirs)}")
    return errors


def reference_only_files(files: list[str], policy: dict) -> list[str]:
    return [f for f in files if f.startswith(tuple(policy["assets"]["reference_only_dirs"]))]


# --- Report -------------------------------------------------------------------

GROUP_TITLE = {
    "client": "В приложениях (pa-frb, pa-ffi)",
    "server": "Только в сервере (pa-server)",
    "tools": "Только сборка, тесты и инструменты",
}


def _md(text: str) -> str:
    return text.replace("|", "\\|")


def _counts(items: list[str]) -> str:
    acc: dict[str, int] = {}
    for i in items:
        acc[i] = acc.get(i, 0) + 1
    return ", ".join(f"{k} — {v}" for k, v in sorted(acc.items(), key=lambda kv: (-kv[1], kv[0])))


def render_report(crates: list[Crate], pubs: list[PubPackage], mapping: dict[str, str],
                  natives: list[Native], refs: list[str], policy: dict) -> str:
    lock = hashlib.sha256((ROOT / "Cargo.lock").read_bytes()).hexdigest()[:12]
    out = [
        f"<!-- {SPDX_TAG}: MPL-2.0 -->",
        "<!-- Сгенерировано: python3 tools/legal/licence_audit.py report — руками не править. -->",
        "",
        "# Лицензии зависимостей (сгенерированная таблица)",
        "",
        "Политика, чек-лист ассетов и решения — в [`licence-audit.md`](licence-audit.md) (LEGAL-009). "
        "Эта таблица — снимок на момент генерации; в каждом релизе свежая версия и тексты лицензий "
        f"Rust-крейтов кладутся в `kinolune-<версия>-licenses.tar.gz`. Cargo.lock: `{lock}`.",
        "",
        "## Сводка",
        "",
        "| Группа | Сколько | Лицензии |",
        "|---|---|---|",
    ]
    for g in ("client", "server", "tools"):
        sel = [c.license for c in crates if c.group == g]
        out.append(f"| Rust: {GROUP_TITLE[g]} | {len(sel)} | {_md(_counts(sel))} |")
    hosted = [p for p in pubs if p.source == "hosted"]
    out.append(f"| Dart/Flutter: пакеты pub.dev | {len(hosted)} | {_md(_counts([mapping.get(p.name, 'UNKNOWN') for p in hosted]))} |")
    out.append(f"| Нативные библиотеки | {len(natives)} | {_md(_counts([n.license for n in natives]))} |")
    out.append(f"| Референсы `LicenseRef-Reference-Only` | {len(refs)} | только в `docs/design/references/`, в сборки не входят |")
    out += ["", "## Нативные библиотеки", "",
            "| Компонент | Версия | Лицензия | Рецепт | Где поставляется |", "|---|---|---|---|---|"]
    for n in natives:
        out.append(f"| {n.name} | {_md(n.version)} | {_md(n.license)} | `{n.origin}` | {_md(n.ships)} |")
    out += ["", "## Dart и Flutter", "",
            "Flutter SDK (`flutter`, `flutter_localizations`, `sky_engine` и др.) — BSD-3-Clause; "
            "наши пакеты из `clients/flutter/packages` — MPL-2.0 (кроме форков media_kit — MIT, см. `REUSE.toml`).",
            "", "| Пакет | Версия | Лицензия | Зависимость | Lock-файлы |", "|---|---|---|---|---|"]
    for p in hosted:
        locks = ", ".join(Path(lf).parent.name for lf in p.lockfiles)
        out.append(f"| {p.name} | {p.version} | {_md(mapping.get(p.name, 'UNKNOWN'))} | {p.dependency} | {locks} |")
    for g in ("client", "server", "tools"):
        out += ["", f"## Rust: {GROUP_TITLE[g]}", "", "| Крейт | Версия | Лицензия |", "|---|---|---|"]
        for c in crates:
            if c.group == g:
                out.append(f"| {c.name} | {c.version} | {_md(c.license)} |")
    return "\n".join(out) + "\n"


# --- Notices ------------------------------------------------------------------

_LICENCE_FILE = re.compile(r"^(LICEN[CS]E|COPYING|NOTICE|COPYRIGHT|UNLICENSE)", re.I)


def write_notices(out_dir: Path, crates: list[Crate], report: str) -> int:
    out_dir.mkdir(parents=True, exist_ok=True)
    lines = [
        "# Kinolune — Rust crates in the apps",
        "",
        "The Kinolune core (`pa_core`, `PACore`) is written in Rust and statically links",
        "the crates below. Each section gives the crate, its SPDX licence expression and",
        "the licence and notice files shipped in its source package.",
        "",
    ]
    missing = 0
    seen: dict[str, str] = {}
    for c in crates:
        if c.group != "client":
            continue
        lines += [f"## {c.name} {c.version}", "", f"Licence: {c.license}"]
        if c.repository:
            lines.append(f"Source: {c.repository}")
        lines.append("")
        files = sorted(p for p in c.manifest_dir.iterdir() if p.is_file() and _LICENCE_FILE.match(p.name)) \
            if c.manifest_dir.is_dir() else []
        if not files:
            missing += 1
            lines += ["(No licence file in the crate package; the SPDX text of the licence above "
                      "applies, see licenses/.)", ""]
        for f in files:
            body = f.read_text(encoding="utf-8", errors="replace").rstrip()
            digest = hashlib.sha256(body.encode()).hexdigest()
            if digest in seen:
                lines += [f"### {f.name}", "", f"Same text as {seen[digest]} above.", ""]
                continue
            seen[digest] = f"{f.name} of {c.name} {c.version}"
            lines += [f"### {f.name}", "", "```text", body, "```", ""]
    (out_dir / "RUST-CRATES.md").write_text("\n".join(lines), encoding="utf-8")
    (out_dir / "DEPENDENCIES.md").write_text(report, encoding="utf-8")
    print(f"notices: {sum(c.group == 'client' for c in crates)} client crates "
          f"({missing} without a licence file) -> {out_dir}")
    return 0


# --- CLI ----------------------------------------------------------------------


def load_policy() -> dict:
    return tomllib.loads(POLICY.read_text(encoding="utf-8"))


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("check", "report", "notices"):
        sp = sub.add_parser(name)
        sp.add_argument("--metadata", help="saved `cargo metadata` JSON instead of running cargo")
        if name == "report":
            sp.add_argument("--out", type=Path, default=REPORT)
        if name == "notices":
            sp.add_argument("out_dir", type=Path)
    sp = sub.add_parser("pub-scan")
    sp.add_argument("--pub-cache", type=Path,
                    default=Path(os.environ.get("PUB_CACHE", Path.home() / ".pub-cache")))
    sp.add_argument("--refresh", action="store_true", help="re-detect every package, dropping manual fixes")
    args = ap.parse_args(argv)

    if args.cmd == "pub-scan":
        return pub_scan(args.pub_cache, args.refresh)

    policy = load_policy()
    crates = rust_crates(cargo_metadata(args.metadata))
    pubs = pub_packages()
    mapping = pub_map()
    natives = native_components(policy)
    files = git_files()

    if args.cmd == "check":
        errors = (check_rust(crates) + check_pub(pubs, policy, mapping)
                  + check_native(natives, policy) + check_swiftpm(files, policy) + check_assets(files, policy))
        for e in errors:
            print(f"::error::{e}" if os.environ.get("GITHUB_ACTIONS") else f"error: {e}")
        stale = REPORT.is_file() and REPORT.read_text(encoding="utf-8") != render_report(
            crates, pubs, mapping, natives, reference_only_files(files, policy), policy)
        if stale:
            msg = "docs/legal/dependency-licences.md is out of date (python3 tools/legal/licence_audit.py report)"
            print(f"::warning::{msg}" if os.environ.get("GITHUB_ACTIONS") else f"warning: {msg}")
        hosted = sum(p.source == "hosted" for p in pubs)
        print(f"licence audit: {len(crates)} crates, {hosted} pub packages, {len(natives)} native components, "
              f"{len(files)} files — {len(errors)} problem(s)")
        return 1 if errors else 0

    report = render_report(crates, pubs, mapping, natives, reference_only_files(files, policy), policy)
    if args.cmd == "report":
        args.out.write_text(report, encoding="utf-8")
        print(f"report: {args.out}")
        return 0
    return write_notices(args.out_dir, crates, report)


if __name__ == "__main__":
    sys.exit(main())
