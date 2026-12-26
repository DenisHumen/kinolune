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

A claim that failed after the push (say `gh pr create` hit a network error)
leaves the remote branch without a PR. Running the same command again resumes
it: when the only remote branch naming the task is exactly the planned branch
and no open PR names the task, `claim` reuses that branch (and the worktree, if
it is on that branch) and only opens the draft PR.

A task that is not in the plan yet (REPO-021) is claimed by its workstream:

    python3 tools/roadmap/roadmap.py claim BUG --new "[P2] Title" --scope lib --slug x

The number is the next one free on `origin/main`, in the open PRs and in the
remote branches, so two machines do not give one number to two tasks. Its file
docs/tasks/<workstream>/<ID>.md is written by the claimant.

`check_pr` is the other half (REPO-021, workflow DCO): a PR is red while an
older open PR holds the same task, however the two were opened.

`check_task_files` (REPO-022, the same workflow): a PR that names a task in its
title updates the file of that task, so the plan says what is written.

Every `git` and `gh` call goes through one injectable `run` function, so the
unit tests (test_claim.py) need neither git nor GitHub. `gh` gets argument
lists, never a shell; the PR body goes through stdin.
"""

from __future__ import annotations

import argparse
import io
import json
import tarfile
import tempfile
from datetime import datetime, timedelta, timezone
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

import roadmap
from assemble import assemble, available, read_roadmap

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
        # UTF-8 by name: Windows would read Russian titles in its own code page.
        res = subprocess.run(cmd, input=input, capture_output=True, encoding="utf-8",
                             timeout=300)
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

    def commands(self, resume: bool = False,
                 have_worktree: bool = False) -> list[tuple[list[str], str | None]]:
        """Mutating commands, in order, with their stdin.

        `resume`: the branch is already on origin (an earlier claim stopped
        after the push), so only the worktree (when missing) and the PR remain.
        """
        wt = str(self.worktree)
        pr = (["gh", "pr", "create", "--draft", "--base", "main", "--head", self.branch,
               "--title", self.title, "--body-file", "-"], self.body)
        if resume:
            out: list[tuple[list[str], str | None]] = []
            if not have_worktree:
                out.append((["git", "worktree", "add", "-B", self.branch, wt,
                             f"origin/{self.branch}"], None))
            return out + [pr]
        return [
            (["git", "worktree", "add", wt, "-b", self.branch, BASE], None),
            (["git", "-C", wt, "commit", "-q", "-s", "--allow-empty",
              "-m", self.commit_message], None),
            (["git", "-C", wt, "push", "-u", "origin", self.branch], None),
            pr,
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


#: A line of the PR body that says two PRs of one task are meant.
TOGETHER_RE = re.compile(r"^\s*(?:Вместе с|Together with)\b(?P<prs>[^\n]*)", re.M | re.I)


def together(body: str) -> set[int]:
    """Numbers of the PRs this one shares its task with on purpose."""
    return {int(n) for line in TOGETHER_RE.finditer(body or "")
            for n in re.findall(r"(?:#|/pull/)(\d+)", line["prs"])}


def pr_ids(pr: dict) -> set[str]:
    """Tasks a PR holds: IDs of its title and of its branch."""
    ids = set(roadmap.PR_ID_RE.findall(str(pr.get("title", ""))))
    m = re.match(rf"[a-z]+/({roadmap.ID_RE})(?:-|$)", str(pr.get("headRefName", "")))
    return ids | ({m[1]} if m else set())


def double_claims(number: int, prs: list[dict]) -> list[tuple[str, dict]]:
    """Tasks of PR `number` that an older open PR holds, with that PR."""
    mine = next((p for p in prs if int(p.get("number", 0)) == number), None)
    if mine is None:
        return []
    meant = together(str(mine.get("body", "")))
    return [(task_id, pr) for task_id in sorted(pr_ids(mine))
            for pr in claiming_prs(prs, task_id)
            if int(pr.get("number", 0)) < number
            and int(pr.get("number", 0)) not in meant and not stale(pr)]


def next_id(workstream: str, tasks: list[roadmap.Task], prs: list[dict],
            branches: list[str]) -> str:
    """The first number after every one taken on main, in a PR or a branch."""
    taken = {t.id for t in tasks}
    for pr in prs:
        taken |= pr_ids(pr)
    for branch in branches:
        taken |= pr_ids({"headRefName": branch})
    numbers = [int(i[len(workstream) + 1:]) for i in taken
               if re.fullmatch(rf"{re.escape(workstream)}-\d{{3}}", i)]
    return f"{workstream}-{max(numbers, default=0) + 1:03d}"


def remote_branches(ls_remote: str) -> list[str]:
    out = []
    for line in ls_remote.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].startswith("refs/heads/"):
            out.append(parts[1][len("refs/heads/"):])
    return out


#: Any bracketed tag in a title: `[cloud]`, a BUG priority `[P1]`, ...
ANY_TAG_RE = re.compile(r"\[[^\]]*\]")


def default_slug(title: str) -> str:
    """ASCII words of the title (titles are mostly Russian), at most four.

    Bracketed tags (`[cloud]`, `[P2]`) are not part of the name.
    """
    clean = ANY_TAG_RE.sub("", title)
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


#: REPO-018: a draft claim PR untouched for this long may be taken over by
#: another agent (owner 2026-12-15: «прошло 3 дня — другой агент может забрать»).
STALE_DAYS = 3


def stale(pr: dict, now: datetime | None = None) -> bool:
    """A draft claim PR not updated for [STALE_DAYS]: the task is free again."""
    if not pr.get("isDraft"):
        return False
    updated = pr.get("updatedAt")
    if not updated:
        return False
    at = datetime.fromisoformat(str(updated).replace("Z", "+00:00"))
    return (now or datetime.now(timezone.utc)) - at > timedelta(days=STALE_DAYS)


def base_roadmap(run: Runner) -> str:
    """The ROADMAP of BASE: assembled from its plan and task files
    (REPO-018), else its docs/ROADMAP.md."""
    try:
        has_plan = bool(run(["git", "cat-file", "-p", f"{BASE}:docs/roadmap/plan.md"]).strip())
    except Exception:  # noqa: BLE001 - an old base or a test runner: the ROADMAP file
        has_plan = False
    if not has_plan:
        return run(["git", "show", f"{BASE}:{ROADMAP_PATH}"])
    with tempfile.TemporaryDirectory() as tmp:
        try:
            data = subprocess.run(
                ["git", "archive", BASE, "docs/roadmap", "docs/tasks"],
                check=True, capture_output=True,
            ).stdout
        except (subprocess.CalledProcessError, FileNotFoundError):
            return run(["git", "show", f"{BASE}:{ROADMAP_PATH}"])
        with tarfile.open(fileobj=io.BytesIO(data)) as tar:
            tar.extractall(tmp, filter="data")
        root = Path(tmp)
        if not available(root):
            return run(["git", "show", f"{BASE}:{ROADMAP_PATH}"])
        return assemble(root)


def open_prs(run: Runner) -> list[dict]:
    out = run(["gh", "pr", "list", "--state", "open", "--limit", "500",
               "--json", "number,title,headRefName,url,isDraft,updatedAt,body"])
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
            text = read_roadmap(Path(args.file))
        else:
            text = base_roadmap(run)
        tasks, report = roadmap.lint(text)
        if args.new:
            workstreams = {t.workstream for t in tasks}
            if task_id not in workstreams:
                return refuse(f"--new takes a workstream ({', '.join(sorted(workstreams))}), "
                              f"not {args.id}: the number is given here")
            task_id = next_id(task_id, tasks, open_prs(run),
                              remote_branches(run(["git", "ls-remote", "--heads", "origin"])))
            task = roadmap.parse(f"- [ ] **{task_id}** {args.new.strip()}\n")[0]
        else:
            # An error in another task (say a number given twice) must not
            # stop everybody's claims: they would be made by hand then.
            broken = [e for e in report.errors if re.search(rf"\b{task_id}\b", str(e))]
            if broken:
                return refuse(f"{task_id} has lint errors on {BASE}: {broken[0]}")
            why = refusal(task_id, tasks)
            if why:
                return refuse(why)
            task = next(t for t in tasks if t.id == task_id)

        taken = [p for p in claiming_prs(open_prs(run), task_id) if not stale(p)]
        if taken:
            pr = taken[0]
            return refuse(f"{task_id} is already in work: PR #{pr.get('number')} {pr.get('url', '')}")
        try:
            plan = make_plan(task, args, main_checkout)
        except ValueError as exc:
            return refuse(str(exc))

        branches = [b for b in remote_branches(run(["git", "ls-remote", "--heads", "origin"]))
                    if branch_names_task(b, task_id)]
        # No open PR but our exact branch is on origin: an earlier claim
        # stopped after the push. Finish it instead of refusing forever.
        resume = branches == [plan.branch]
        if branches and not resume:
            return refuse(
                f"{task_id} already has a remote branch without a PR: {', '.join(branches)}. "
                "If it is left from your own failed claim, rerun with the same --type/--slug "
                "to resume it, or delete it (git push origin --delete <branch>)"
            )
        have_worktree = plan.worktree.exists()
        if have_worktree:
            if not resume:
                return refuse(f"worktree path exists: {plan.worktree}")
            head = run(["git", "-C", str(plan.worktree), "rev-parse", "--abbrev-ref", "HEAD"])
            if head.strip() != plan.branch:
                return refuse(f"worktree path exists and is not on {plan.branch}: {plan.worktree}")

        if task.state:
            say(f"{task_id} state: {task.state_text}")
        elif not args.new:
            say(f"{task_id} has no state: search the code for it before writing")

        if args.dry_run:
            what = "resumed (branch already pushed)" if resume else "claimed"
            say(f"dry run: {task_id} can be {what}; would run:")
            for cmd, stdin in plan.commands(resume, have_worktree):
                say("  " + " ".join(_quote(c) for c in cmd) + ("  < body" if stdin else ""))
            return EXIT_OK

        if resume:
            say(f"resuming the claim of {task_id}: {plan.branch} is on origin without a PR")
        url = ""
        for cmd, stdin in plan.commands(resume, have_worktree):
            url = run(cmd, input=stdin) if stdin is not None else run(cmd)
        url = url.strip()
        say(f"claimed {task_id}: {url}")
        say(f"worktree: {plan.worktree} (branch {plan.branch})")
        if args.new:
            say(f"{task_id} is not in the plan yet: write "
                f"docs/tasks/{task.workstream}/{task_id}.md in the first commit")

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
        if exc.cmd[:3] == ["gh", "pr", "create"]:
            branch = exc.cmd[exc.cmd.index("--head") + 1]
            print(
                f"{branch} is pushed but has no PR, so the task still looks free: run the "
                "same claim command again to finish (it resumes), or delete the branch "
                f"with `git push origin --delete {branch}`",
                file=err,
            )
        return EXIT_REFUSED


def _quote(arg: str) -> str:
    return arg if re.fullmatch(r"[\w@%+=:,./\[\]-]+", arg) else "'" + arg.replace("'", "'\\''") + "'"


def check_pr(number: int, run: Runner = subprocess_run, out=sys.stdout, err=sys.stderr) -> int:
    """CI: 1 when an older open PR holds a task of this one."""
    try:
        doubles = double_claims(number, open_prs(run))
    except CommandError as exc:
        print(f"claims not checked: {exc}", file=err)
        return EXIT_REFUSED
    for task_id, pr in doubles:
        print(f"::error title=Task already taken::{task_id} is held by the older PR "
              f"#{pr.get('number')} {pr.get('url', '')}. Close this one, or, when both are "
              f"meant, write a line \"Вместе с #{pr.get('number')}\" in its description.", file=out)
    if not doubles:
        print("no older open PR holds the tasks of this one", file=out)
    return EXIT_REFUSED if doubles else EXIT_OK


#: PRs that owe no task file: a release and a revert (Dependabot by author).
FREE_TITLE_RE = re.compile(r"^(?:chore\(release\)|revert\b)", re.I)
DEPENDABOT = frozenset({"dependabot", "dependabot[bot]", "app/dependabot"})


def missing_task_files(pr: dict, files: list[str]) -> list[str]:
    """IDs of the title whose task file and notes the PR leaves alone."""
    title = str(pr.get("title", ""))
    author = str((pr.get("author") or {}).get("login", ""))
    if pr.get("isDraft") or author in DEPENDABOT or FREE_TITLE_RE.match(title):
        return []
    touched = {m[1] for f in files if (m := re.fullmatch(
        rf"docs/(?:tasks/(?:[^/]+/)+|roadmap/notes/)({roadmap.ID_RE})\.md", f))}
    return [i for i in dict.fromkeys(roadmap.PR_ID_RE.findall(title)) if i not in touched]


def check_task_files(number: int, run: Runner = subprocess_run, out=sys.stdout,
                     err=sys.stderr) -> int:
    """CI: 1 when the PR names a task in its title but not in its files."""
    try:
        pr = json.loads(run(["gh", "pr", "view", str(number), "--json", "title,isDraft,author"]))
        # `gh pr view --json files` stops at 100 files; a moved file has two names.
        files = run(["gh", "api", "--paginate",
                     f"repos/{{owner}}/{{repo}}/pulls/{number}/files?per_page=100",
                     "--jq", ".[] | .filename, (.previous_filename // empty)"]).splitlines()
    except CommandError as exc:
        print(f"task files not checked: {exc}", file=err)
        return EXIT_REFUSED
    missing = missing_task_files(pr, files)
    for task_id in missing:
        print(f"::error title=Task file not updated::{task_id} is in the title, but this PR does "
              f"not change its file: tick docs/tasks/{roadmap.workstream_of(task_id)}/{task_id}.md "
              f"or write there what is left (line «Состояние»), or in "
              f"docs/roadmap/notes/{task_id}.md.", file=out)
    if not missing:
        print("every task of the title has its file in this PR (or none is owed)", file=out)
    return EXIT_REFUSED if missing else EXIT_OK


def cmd_task_files(args: argparse.Namespace) -> int:
    return check_task_files(args.pr)


def cmd_claims(args: argparse.Namespace) -> int:
    return check_pr(args.pr)


def cmd_claim(args: argparse.Namespace) -> int:
    return claim(args)
