# SPDX-License-Identifier: MPL-2.0
"""REPO-018: the ROADMAP is assembled from one file per task.

`docs/roadmap/plan.md` holds everything that is not a task (milestones,
owner decisions, sections, critical path) with a marker
`<!-- tasks: WS -->` where the tasks of workstream WS go. Each task lives
in `docs/tasks/<WS>/<ID>.md` (open) or `docs/tasks/done/<WS>/<ID>.md`
(ticked): a PR about one task changes one file, so parallel PRs do not
conflict. `assemble()` gives the ROADMAP text the tools parse.
"""

from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLAN = Path("docs/roadmap/plan.md")
TASKS = Path("docs/tasks")
MARKER_RE = re.compile(r"^<!-- tasks: (?P<ws>[A-Z]+(?:-[A-Z]+)*) -->$")
ID_NUM_RE = re.compile(r"^(?P<ws>[A-Z]+(?:-[A-Z]+)*)-(?P<num>\d{3})$")


def workstream(task_id: str) -> str:
    m = ID_NUM_RE.match(task_id)
    return m.group("ws") if m else task_id


def _key(path: Path) -> tuple[int, str]:
    m = ID_NUM_RE.match(path.stem)
    return (int(m.group("num")) if m else 0, path.stem)


def task_files(root: Path, ws: str) -> list[Path]:
    """The files of workstream `ws`, open and done, in ID order."""
    files = list((root / TASKS / ws).glob("*.md")) + list((root / TASKS / "done" / ws).glob("*.md"))
    return sorted(files, key=_key)


def available(root: Path = ROOT) -> bool:
    return (root / PLAN).is_file() and (root / TASKS).is_dir()


def assemble(root: Path = ROOT) -> str:
    """The full ROADMAP text: the plan with each marker replaced by its tasks."""
    out: list[str] = []
    for line in (root / PLAN).read_text(encoding="utf-8").splitlines():
        m = MARKER_RE.match(line)
        if not m:
            out.append(line)
            continue
        for f in task_files(root, m.group("ws")):
            out.extend(f.read_text(encoding="utf-8").rstrip("\n").splitlines())
    return "\n".join(out) + "\n"


def read_roadmap(path: Path) -> str:
    """The ROADMAP text at `path`; the assembled one when `path` is the
    repository's ROADMAP and the plan and task files exist."""
    root = path.resolve().parents[1]
    if path.name == "ROADMAP.md" and available(root):
        return assemble(root)
    return path.read_text(encoding="utf-8")
