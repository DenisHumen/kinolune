#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The map of the final audit covers the whole repository (QA-021).

  audit_map.py check          every file has a row, every row has a file, marks are commits
  audit_map.py files [PATH]   every file with its row and marks
  audit_map.py stale          rows whose files changed after the commit in a mark
  audit_map.py left           how much of the project each audit still has to look at

A row of docs/qa/final-audit/map.md is a directory (`core/fuzz/`) or a pattern in one
directory (`server/*`). The longest matching row wins, so a directory can be split later.
Standard library only.
"""

from __future__ import annotations

import argparse
import fnmatch
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAP = ROOT / "docs" / "qa" / "final-audit" / "map.md"
AUDITS = ("Качество", "Улучшено", "Безопасность", "Уязвимости", "Живые тесты")
TODO, NOT_NEEDED = "—", "·"
COMMIT = re.compile(r"[0-9a-f]{9,40}")


@dataclass
class Row:
    path: str
    purpose: str
    marks: list[str]
    line: int

    def matches(self, file: str) -> bool:
        if self.path.endswith("/"):
            return file.startswith(self.path)
        return file.count("/") == self.path.count("/") and fnmatch.fnmatchcase(file, self.path)

    @property
    def weight(self) -> tuple[int, int]:
        """How exact the row is: its literal part, then its whole length."""
        return len(self.path.split("*")[0]), len(self.path)


def parse(text: str) -> tuple[list[Row], list[str]]:
    rows, errors = [], []
    for n, line in enumerate(text.splitlines(), 1):
        if not line.startswith("| `"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != 2 + len(AUDITS):
            errors.append(f"line {n}: {len(cells)} cells instead of {2 + len(AUDITS)}")
            continue
        row = Row(cells[0].strip("`"), cells[1], cells[2:], n)
        if not row.purpose:
            errors.append(f"line {n}: {row.path} has no purpose")
        for audit, mark in zip(AUDITS, row.marks):
            if mark not in (TODO, NOT_NEEDED) and not COMMIT.fullmatch(mark.strip("`")):
                errors.append(f"line {n}: {row.path}, «{audit}»: {mark!r} is not a commit")
        rows.append(row)
    seen: dict[str, int] = {}
    for row in rows:
        if row.path in seen:
            errors.append(f"line {row.line}: {row.path} is already on line {seen[row.path]}")
        seen.setdefault(row.path, row.line)
    return rows, errors


def assign(files: list[str], rows: list[Row]) -> dict[str, Row | None]:
    ordered = sorted(rows, key=lambda r: r.weight, reverse=True)
    return {f: next((r for r in ordered if r.matches(f)), None) for f in files}


def check(files: list[str], rows: list[Row]) -> list[str]:
    owner = assign(files, rows)
    lost = [f for f, r in owner.items() if r is None]
    used = {id(r) for r in owner.values()}
    errors = [f"no row for {f}" for f in lost[:20]]
    if len(lost) > 20:
        errors.append(f"… and {len(lost) - 20} more files without a row")
    return errors + [
        f"line {r.line}: {r.path} matches no file of its own" for r in rows if id(r) not in used
    ]


def git(*args: str) -> str:
    return subprocess.run(
        ("git", "-c", "core.quotePath=false", *args), cwd=ROOT, check=True, text=True, capture_output=True
    ).stdout


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=("check", "files", "stale", "left"))
    ap.add_argument("path", nargs="?", default="", help="only files under this path (files)")
    args = ap.parse_args()

    files = git("ls-files").splitlines()
    rows, errors = parse(MAP.read_text(encoding="utf-8"))
    owner = assign(files, rows)

    if args.command == "check":
        errors += check(files, rows)
        for e in errors:
            print(f"error: {e}", file=sys.stderr)
        if errors:
            print(f"Add or fix rows in {MAP.relative_to(ROOT)}", file=sys.stderr)
            return 1
        print(f"audit map ok: {len(files)} files in {len(rows)} rows")
    elif args.command == "files":
        for f, r in owner.items():
            if f.startswith(args.path):
                print(f, r.path if r else "NO ROW", *(r.marks if r else ()), sep="\t")
    elif args.command == "stale":
        changed: dict[str, set[str]] = {}
        for r in rows:
            for audit, mark in zip(AUDITS, r.marks):
                sha = mark.strip("`")
                if not COMMIT.fullmatch(sha):
                    continue
                if sha not in changed:
                    changed[sha] = set(git("diff", "--name-only", sha, "HEAD").splitlines())
                again = [f for f in changed[sha] if owner.get(f) is r]
                if again:
                    print(f"{r.path}, «{audit}» ({sha}): {len(again)} changed")
                    print(*(f"  {f}" for f in sorted(again)), sep="\n")
    else:
        for i, audit in enumerate(AUDITS):
            need = [r for r in owner.values() if r and r.marks[i] != NOT_NEEDED]
            todo = sum(r.marks[i] == TODO for r in need)
            print(f"{audit}: {len(need) - todo} of {len(need)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
