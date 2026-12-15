# SPDX-License-Identifier: MPL-2.0
"""REPO-018, one-off: split docs/ROADMAP.md into docs/roadmap/plan.md and
one file per task under docs/tasks/ (see assemble.py)."""

from __future__ import annotations

import re
import sys
from pathlib import Path

from assemble import PLAN, TASKS, workstream

TASK_RE = re.compile(r"^- \[(?P<mark>[ xX])\] (?:~~)?\*\*(?P<id>[A-Z]+(?:-[A-Z]+)*-\d{3})\*\*")


def main(root: Path) -> int:
    lines = (root / "docs/ROADMAP.md").read_text(encoding="utf-8").splitlines()
    plan: list[str] = []
    placed: set[str] = set()
    i = 0
    n = 0
    while i < len(lines):
        m = TASK_RE.match(lines[i])
        if not m:
            plan.append(lines[i])
            i += 1
            continue
        j = i + 1
        while j < len(lines) and lines[j].startswith("  ") and not TASK_RE.match(lines[j]):
            j += 1
        tid = m.group("id")
        ws = workstream(tid)
        done = m.group("mark") in "xX"
        d = root / TASKS / ("done" if done else "") / ws
        d.mkdir(parents=True, exist_ok=True)
        (d / f"{tid}.md").write_text("\n".join(lines[i:j]) + "\n", encoding="utf-8")
        n += 1
        if ws not in placed:
            plan.append(f"<!-- tasks: {ws} -->")
            placed.add(ws)
        i = j
    (root / PLAN).parent.mkdir(parents=True, exist_ok=True)
    (root / PLAN).write_text("\n".join(plan) + "\n", encoding="utf-8")
    print(f"{n} tasks, {len(placed)} workstreams")
    return 0


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]))
