# SPDX-License-Identifier: MPL-2.0
"""Claim a ROADMAP task in one step (REPO-016).

    python3 tools/roadmap/roadmap.py claim ID [--slug S] [--type T] [--scope S]
                                              [--summary TEXT] [--dry-run]

An open draft PR with `[ID]` in its title is how the repository marks a task
«в работе» (docs/ROADMAP.md §0.2). `claim` makes that PR right away, so two
agents on different machines do not start the same task:

1. `git fetch origin` and read docs/ROADMAP.md from `origin/main` (not the
   possibly stale local copy);
2. refuse when the task is unknown, done, cancelled, `(owner)`, blocked, has
   open deps, is named by an open PR (`[ID]` in the title or `type/ID-…` as
   the head branch) or by a remote branch `*/ID-*`;
3. otherwise: worktree + branch `<type>/<ID>-<slug>` from `origin/main`, an
   empty signed commit `chore: claim [ID]`, push, draft PR whose body says it
   is a claim;
4. look at the open PRs again: if another PR named the task first (two claims
   raced), say so and exit 3 — the later claimant closes its PR.

Every `git` and `gh` call goes through one injectable `run` function, so the
unit tests (test_claim.py) need neither git nor GitHub. `gh` gets argument
lists, never a shell; the PR body goes through stdin.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

import roadmap

SLUG_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
ROADMAP_PATH = "docs/ROADMAP.md"
BASE = "origin/main"

#: Exit codes: 0 claimed (or dry run ok), 1 refused / failed, 3 lost a race.
EXIT_OK, EXIT_REFUSED, EXIT_RACE = 0, 1, 3


class CommandError(Exception):
    def __init__(self, cmd: list[str], code: int, stderr: str) -> None:
        super().__init__(f"`{' '.join(cmd)}` failed ({code}): {stderr.strip()}")
        self.cmd, self.code, self.stderr = cmd, code, stderr


#: run(cmd, input) -> stdout; raises CommandError on a non-zero exit.
Runner = Callable[..., str]


def subprocess_run(cmd: list[str], input: str | None = None) -> str:
    try:
        res = subprocess.run(cmd, input=input, capture_output=True, text=True, timeout=300)
    except (OSError, subprocess.SubprocessError) as exc:
        raise CommandError(cmd, -1, str(exc)) from exc
    if res.returncode != 0:
        raise CommandError(cmd, res.returncode, res.stderr)
    return res.stdout


@dataclass
class Plan:
    task: roadmap.Task
    branch: str
    worktree: Path
    title: str
    body: str
    commit_message: str

    def commands(self) -> list[tuple[list[str], str | None]]:
        """Mutating commands, in order, with their stdin."""
        wt = str(self.worktree)
        return [
            (["git", "worktree", "add", wt, "-b", self.branch, BASE], None),
            (["git", "-C", wt, "commit", "-q", "-s", "--allow-empty",
              "-m", self.commit_message], None),
            (["git", "-C", wt, "push", "-u", "origin", self.branch], None),
            (["gh", "pr", "create", "--draft", "--base", "main", "--head", self.branch,
              "--title", self.title, "--body-file", "-"], self.body),
        ]


# --- pure checks ------------------------------------------------------------


def refusal(task_id: str, tasks: list[roadmap.Task]) -> str | None:
    """Why the task may not be claimed by its ROADMAP state, or None."""
    by_id = {t.id: t for t in tasks}
    t = by_id.get(task_id)
    if t is None:
        return f"{task_id} is not in {ROADMAP_PATH} on {BASE}"
    if t.cancelled:
        return f"{task_id} is cancelled"
    if t.done:
        return f"{task_id} is already done ([x] on {BASE})"
    if t.owner:
        return f"{task_id} is an (owner) task: agents do not take it"
    blockers = [b for b in t.blocked_by if not (b in by_id and by_id[b].done)]
    if blockers:
        return f"{task_id} is blocked by {', '.join(blockers)}"
    open_deps = [d for d in t.deps if not (d in by_id and by_id[d].done)]
    if open_deps:
        return f"{task_id} has open deps: {', '.join(open_deps)}"
    return None


def branch_names_task(branch: str, task_id: str) -> bool:
    """`type/ID-slug` or `type/ID` (any type, case-insensitive ID)."""
    _, sep, rest = branch.partition("/")
    if not sep:
        return False
    head = rest.split("/")[-1].upper()
    return head == task_id or head.startswith(task_id + "-")


def claiming_prs(prs: list[dict], task_id: str) -> list[dict]:
    """Open PRs that name the task in the title or the head branch."""
    out = []
    for pr in prs:
        in_title = task_id in roadmap.PR_ID_RE.findall(str(pr.get("title", "")))
        if in_title or branch_names_task(str(pr.get("headRefName", "")), task_id):
            out.append(pr)
    return sorted(out, key=lambda p: int(p.get("number", 0)))


def remote_branches(ls_remote: str) -> list[str]:
    out = []
    for line in ls_remote.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].startswith("refs/heads/"):
            out.append(parts[1][len("refs/heads/"):])
    return out


def default_slug(title: str) -> str:
    """ASCII words of the title (titles are mostly Russian), at most four."""
    clean = roadmap.TITLE_TAG_RE.sub("", title)
    words = re.findall(r"[a-z0-9]+", clean.lower())
    return "-".join(words[:4]) or "work"


def default_type(task_id: str) -> str:
    return "fix" if roadmap.workstream_of(task_id) == "BUG" else "feat"


def default_scope(task_id: str) -> str | None:
    ws = roadmap.workstream_of(task_id)
    return None if ws in ("BUG", "DEC") else ws.lower()


def make_plan(task: roadmap.Task, args: argparse.Namespace, main_checkout: Path) -> Plan:
    slug = args.slug or default_slug(task.title)
    if not SLUG_RE.match(slug):
        raise ValueError(f"bad slug {slug!r}: lowercase ASCII words joined by '-'")
    type_ = args.type or default_type(task.id)
    scope = args.scope or default_scope(task.id)
    if scope is None:
        raise ValueError(f"{task.id}: pass --scope (the workstream the fix touches, e.g. lib)")
    branch = f"{type_}/{task.id}-{slug}"
    worktree = Path(args.worktree) if args.worktree else (
        main_checkout / ".claude" / "worktrees" / task.id
    )
    summary = args.summary or f"{slug.replace('-', ' ')}"
    title = f"{type_}({scope}): {summary} [{task.id}]"
    commit_message = f"chore: claim [{task.id}]\n"
    if args.trailer:
        commit_message += "\n" + "\n".join(args.trailer) + "\n"
    body = (
        f"Заявка на задачу **{task.id}** — {roadmap.TITLE_TAG_RE.sub('', task.title).strip()}.\n\n"
        "Draft PR открыт командой `roadmap.py claim`, чтобы задача сразу считалась «в работе» "
        "(docs/ROADMAP.md §0.2) и её не взял другой агент. Работа ещё не начата; описание "
        "(Что / Проверено / Не проверено / Решения владельца) появится по ходу работы.\n"
    )
    return Plan(task, branch, worktree, title, body, commit_message)


# --- the command ------------------------------------------------------------


def open_prs(run: Runner) -> list[dict]:
    out = run(["gh", "pr", "list", "--state", "open", "--limit", "500",
               "--json", "number,title,headRefName,url"])
    return json.loads(out or "[]")


def claim(args: argparse.Namespace, run: Runner = subprocess_run, out=sys.stdout,
          err=sys.stderr) -> int:
    task_id = args.id.upper()

    def say(msg: str) -> None:
        print(msg, file=out)

    def refuse(msg: str) -> int:
        print(f"claim refused: {msg}", file=err)
        return EXIT_REFUSED

    try:
        common_dir = run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"])
        main_checkout = Path(common_dir.strip()).parent
        run(["git", "fetch", "-q", "origin"])
        if args.file:
            text = Path(args.file).read_text(encoding="utf-8")
        else:
            text = run(["git", "show", f"{BASE}:{ROADMAP_PATH}"])
        tasks, report = roadmap.lint(text)
        if report.errors:
            return refuse(f"{ROADMAP_PATH} on {BASE} has lint errors")
        why = refusal(task_id, tasks)
        if why:
            return refuse(why)
        task = next(t for t in tasks if t.id == task_id)

        taken = claiming_prs(open_prs(run), task_id)
        if taken:
            pr = taken[0]
            return refuse(f"{task_id} is already in work: PR #{pr.get('number')} {pr.get('url', '')}")
        branches = [b for b in remote_branches(run(["git", "ls-remote", "--heads", "origin"]))
                    if branch_names_task(b, task_id)]
        if branches:
            return refuse(f"{task_id} already has a remote branch: {', '.join(branches)}")

        try:
            plan = make_plan(task, args, main_checkout)
        except ValueError as exc:
            return refuse(str(exc))
        if plan.worktree.exists():
            return refuse(f"worktree path exists: {plan.worktree}")

        if args.dry_run:
            say(f"dry run: {task_id} can be claimed; would run:")
            for cmd, stdin in plan.commands():
                say("  " + " ".join(_quote(c) for c in cmd) + ("  < body" if stdin else ""))
            return EXIT_OK

        url = ""
        for cmd, stdin in plan.commands():
            url = run(cmd, input=stdin) if stdin is not None else run(cmd)
        url = url.strip()
        say(f"claimed {task_id}: {url}")
        say(f"worktree: {plan.worktree} (branch {plan.branch})")

        # Two agents may have passed the checks at the same moment.
        first = claiming_prs(open_prs(run), task_id)
        if first and not url.endswith(f"/{first[0].get('number')}"):
            print(
                f"race: PR #{first[0].get('number')} claimed {task_id} first; "
                f"close yours ({url}) and pick another task",
                file=err,
            )
            return EXIT_RACE
        return EXIT_OK
    except CommandError as exc:
        print(f"claim failed: {exc}", file=err)
        return EXIT_REFUSED


def _quote(arg: str) -> str:
    return arg if re.fullmatch(r"[\w@%+=:,./\[\]-]+", arg) else "'" + arg.replace("'", "'\\''") + "'"


def cmd_claim(args: argparse.Namespace) -> int:
    return claim(args)
