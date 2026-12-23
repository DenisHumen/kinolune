#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Playback matrix (QA-003): every test sample × platform × engine.

    matrix.py cases  --media DIR --out cases.json      # what the engine tests play
    matrix.py libmpv --media DIR --libmpv LIB --out r.json   # play them with libmpv here
    matrix.py report r1.json r2.json … [--md FILE]     # one table; exit 1 when red

A runner (the Dart test for libmpv, the instrumented test for Media3) reads the
cases and writes `{"platform", "engine", "results": [{"id", "steps"}]}`, where a
step is "ok", "-" (nothing to check in this file) or what went wrong.
`known.toml` names what an engine cannot do and why: such a cell is not red.
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import os
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
sys.path.insert(0, str(REPO / "tools" / "qa" / "media"))
import manifest as mf  # noqa: E402

KNOWN = HERE / "known.toml"
STEPS = ("open", "play", "seek", "tracks")
STEP_TITLES = {"open": "открыть", "play": "играть", "seek": "перемотка", "tracks": "дорожки"}
# Not played by themselves: subtitles, lyrics, cue sheets.
NOT_MEDIA = {".srt", ".ass", ".vtt", ".sup", ".cue", ".lrc"}


def cases(entries: list[dict], media: Path) -> list[dict]:
    """The samples of the manifest that exist under [media], as the runners read them."""
    out = []
    for e in entries:
        path = media / e["path"]
        if path.suffix.lower() in NOT_MEDIA or not path.exists():
            continue
        streams = e.get("streams") or []
        expect = e.get("expect") or {}
        case = {"id": e["id"], "path": e["path"], "fails": expect.get("probe") == "error"}
        # Cut files end early by design.
        if "duration" in expect and "truncated" not in e["id"] and "corrupt" not in e["id"]:
            case["seconds"] = expect["duration"]
        # A sample may leave its streams out of the manifest: then the runner
        # only asks for something that plays.
        if streams:
            kinds = [s["type"] for s in streams]
            case["video"] = "video" in kinds and not any(s.get("attached_pic") for s in streams) \
                and "audio" != kinds[0]
            case["audio"] = kinds.count("audio")
            case["subtitles"] = kinds.count("subtitle")
        out.append(case)
    return out


def missing(entries: list[dict], media: Path) -> list[str]:
    """Synthetic samples that were not generated: a matrix without them would look greener than it is."""
    return [e["id"] for e in entries if e["source"] == "synthetic" and not (media / e["path"]).exists()]


def load_known(path: Path = KNOWN) -> list[dict]:
    with open(path, "rb") as f:
        known = tomllib.load(f).get("known", [])
    for k in known:
        if not k.get("reason") or not k.get("id") or not k.get("engine"):
            raise ValueError(f"{path}: every entry needs id, engine and reason: {k}")
        if k.get("step", STEPS[0]) not in STEPS:
            raise ValueError(f"{path}: unknown step in {k}")
    return known


def excuse(known: list[dict], run: dict, case: str, step: str) -> dict | None:
    for k in known:
        if (fnmatch.fnmatch(case, k["id"]) and fnmatch.fnmatch(run["engine"], k["engine"])
                and fnmatch.fnmatch(run["platform"], k.get("platform", "*"))
                and k.get("step", step) == step):
            return k
    return None


def cell(known: list[dict], run: dict, result: dict | None) -> tuple[str, list[str], list[dict]]:
    """Mark of one file in one run, what is red in it, and the known entries it used."""
    if result is None:
        return "нет", ["не запускался"], []
    red, used = [], []
    for step in STEPS:
        verdict = result["steps"].get(step)
        if verdict in ("ok", "-"):
            continue
        # Nothing follows a step that failed: one line for it is enough.
        if verdict is None and (red or used):
            break
        verdict = verdict or "не проверено"
        k = excuse(known, run, result["id"], step)
        if k:
            used.append(k)
        else:
            red.append(f"{STEP_TITLES[step]}: {verdict}")
    return ("❌" if red else "⚠️" if used else "✅"), red, used


def report(runs: list[dict], known: list[dict]) -> tuple[str, bool]:
    """The Markdown table and whether every cell is fine."""
    ids: list[str] = []
    for run in runs:
        ids += [r["id"] for r in run["results"] if r["id"] not in ids]
    names = [f"{r['platform']} · {r['engine']}" for r in runs]
    lines = ["# Матрица воспроизведения", "",
             "Открыть, играть 10 с или до конца файла, перемотать, сменить дорожки.", "",
             "| Файл | " + " | ".join(names) + " |", "|---|" + "---|" * len(runs)]
    failures, notes, used_all = [], {}, []
    by_run = [{r["id"]: r for r in run["results"]} for run in runs]
    for case in ids:
        row = []
        for run, name, results in zip(runs, names, by_run):
            mark, red, used = cell(known, run, results.get(case))
            row.append(mark)
            failures += [f"- `{case}`, {name}: {r}" for r in red]
            used_all += used
            for k in used:
                notes.setdefault(k["reason"], []).append(f"`{case}`")
        lines.append(f"| `{case}` | " + " | ".join(row) + " |")
    if failures:
        lines += ["", "## Красное", "", *failures]
    if notes:
        lines += ["", "## Известные ограничения (⚠️)", ""]
        lines += [f"- {reason}: {', '.join(dict.fromkeys(where))}" for reason, where in notes.items()]
    # An entry nothing needs any more hides the next failure of that file.
    engines = {r["engine"] for r in runs}
    platforms = {r["platform"] for r in runs}
    stale = [k for k in known if k not in used_all
             and any(fnmatch.fnmatch(e, k["engine"]) for e in engines)
             and any(fnmatch.fnmatch(p, k.get("platform", "*")) for p in platforms)
             and any(fnmatch.fnmatch(i, k["id"]) for i in ids)]
    if stale:
        lines += ["", "## Больше не нужно в known.toml", ""]
        lines += [f"- `{k['id']}` ({k['engine']}): {k['reason']}" for k in stale]
    return "\n".join(lines) + "\n", not failures and bool(ids)


def run_libmpv(args: argparse.Namespace) -> int:
    flutter = shutil.which("flutter")
    if not flutter:
        print("flutter not found", file=sys.stderr)
        return 2
    entries = mf.load()
    gone = missing(entries, args.media)
    if gone and not args.partial:
        print(f"not generated (tools/qa/media/generate.py): {', '.join(gone)}", file=sys.stderr)
        return 2
    out = args.out.resolve()
    case_file = out.with_name(out.stem + ".cases.json")
    case_file.write_text(json.dumps(cases(entries, args.media)), encoding="utf-8")
    out.unlink(missing_ok=True)
    env = os.environ | {"PA_LIBMPV_TESTS": "1", "PA_MATRIX_MEDIA": str(args.media.resolve()),
                        "PA_MATRIX_CASES": str(case_file), "PA_MATRIX_OUT": str(out)}
    if args.libmpv:
        lib = args.libmpv.resolve()
        env["LIBMPV_LIBRARY_PATH"] = str(lib)
        if os.name == "nt":  # its FFmpeg DLLs lie beside it
            env["PATH"] = f"{lib.parent}{os.pathsep}{env['PATH']}"
    if args.only:
        env["PA_MATRIX_ONLY"] = ",".join(args.only)
    code = subprocess.run([flutter, "test", "--no-pub", "test/playback_matrix_libmpv_test.dart"],
                          cwd=args.package, env=env).returncode
    if code or not out.exists():
        print("the player test itself failed", file=sys.stderr)
        return code or 1
    return show([out], None)


def show(files: list[Path], md: Path | None) -> int:
    runs = [json.loads(f.read_text(encoding="utf-8")) for f in files]
    text, green = report(runs, load_known())
    if md:
        md.write_text(text, encoding="utf-8")
    print(text)
    return 0 if green else 1


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("cases")
    c.add_argument("--media", type=Path, required=True)
    c.add_argument("--out", type=Path, required=True)
    m = sub.add_parser("libmpv")
    m.add_argument("--media", type=Path, required=True)
    m.add_argument("--libmpv", type=Path, help="library to load (default: the system's)")
    m.add_argument("--out", type=Path, required=True)
    m.add_argument("--only", nargs="*", help="ids to play (default: all)")
    m.add_argument("--partial", action="store_true", help="play what there is, even with samples missing")
    m.add_argument("--package", type=Path, default=REPO / "clients/flutter/packages/pa_player",
                   help="pa_player checkout to run the test in")
    r = sub.add_parser("report")
    r.add_argument("files", type=Path, nargs="+")
    r.add_argument("--md", type=Path)
    args = ap.parse_args()
    if args.cmd == "cases":
        entries = mf.load()
        gone = missing(entries, args.media)
        if gone:
            print(f"not generated: {', '.join(gone)}", file=sys.stderr)
            return 2
        args.out.write_text(json.dumps(cases(entries, args.media), ensure_ascii=False, indent=1), encoding="utf-8")
        return 0
    return run_libmpv(args) if args.cmd == "libmpv" else show(args.files, args.md)


if __name__ == "__main__":
    sys.exit(main())
