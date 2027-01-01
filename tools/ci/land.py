#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Land pull requests after one CI run (CI-021, docs/dev/ci-affected.md).

    python3 tools/ci/land.py 1338 1336 1341        # check, change nothing
    python3 tools/ci/land.py --yes 1338 1336 1341  # squash-merge them in order
    python3 tools/ci/land.py --only-last 1338 1336 1341

A green pull request is not tested again because another one landed. Pull
requests that touch the same files are made a chain: the branch of each holds
the branch before it. CI of the last one then tests all of them together, and
that one result lands the whole chain.

After a squash merge the next branch of a chain often conflicts with main,
because it holds the same changes as other commits. Its content is known, so
the tool writes the merge commit itself: its tree is the three-way merge of
what main got and what CI tested. Nothing is force-pushed, and any real
conflict stops the tool. `--only-last` stops the CI runs of all but the last.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from typing import Any, Callable

REPO = "DenisHumen/kinolune"

# The checks a landing waits for; the rest are an early signal and run in full
# on main (docs/dev/ci-affected.md). "Discover" and "Plan" come before jobs
# that are not listed until they are done. The last line: no run on main.
QUICK = re.compile(
    r"^(DCO|Rust, server, Flutter$|check \(|clippy|rustfmt|FRB bindings|Hygiene|links$|Roadmap|Workflow lint|Discover|Plan "
    r"|bindings$|Build and check the website|corpus )|GPL"
)
MUST = ("DCO", "Hygiene")
BAD = {"failure", "timed_out", "startup_failure", "action_required"}
# Red when their run was stopped, and never red alone.
SUMMARIES = {"flutter-green", "all-green"}
# Seconds long and different for every pull request: never stopped.
CHEAP_WORKFLOWS = {"DCO"}
# Every night they run in full on main: the last pull request needs them no more.
ON_MAIN = {"Flutter", "Rust", "Flavors"}
# Publishes a page of main and tests nothing; waits for all pull requests.
NOT_CHECKS = {"Progress page"}
# In the merge commits of this tool: the commit CI tested, and the tree.
MARK = "Tested-content"


class Stop(Exception):
    """Why nothing more is landed."""


def run_tool(command: list[str], timeout: int, **how: Any) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(command, capture_output=True, text=True, timeout=timeout, **how)
    except subprocess.TimeoutExpired:
        raise Stop(f"{' '.join(command[:3])}: no answer in {timeout} s, run this again") from None


def gh(path: str, *args: str) -> Any:
    """`gh api` on the repository."""
    done = run_tool(["gh", "api", f"repos/{REPO}/{path}", *args], timeout=60)
    if done.returncode:
        raise Stop(f"gh api {path}: {(done.stderr or done.stdout).strip()[:300]}")
    return json.loads(done.stdout) if done.stdout.strip() else None


class Git:
    def __init__(self, cwd: str = ".", remote: str = "origin") -> None:
        self.cwd, self.remote = cwd, remote

    def run(self, *args: str, ok: tuple[int, ...] = (0,), text: str | None = None) -> tuple[int, str]:
        done = run_tool(["git", *args], timeout=120, cwd=self.cwd, input=text)
        if done.returncode not in ok:
            raise Stop(f"git {args[0]}: {(done.stderr or done.stdout).strip()[:300]}")
        return done.returncode, done.stdout.strip()

    def fetch(self, ref: str) -> str:
        """The commit of `ref`. Not through FETCH_HEAD: another fetch in this
        worktree may write it at the same moment."""
        mine = f"refs/land/{os.getpid()}"
        self.run("fetch", "-q", "--no-write-fetch-head", self.remote, f"+{ref}:{mine}")
        commit = self.run("rev-parse", mine)[1]
        self.run("update-ref", "-d", mine)
        return commit

    def main(self) -> str:
        return self.fetch("refs/heads/main")

    def tested(self, commit: str) -> str | None:
        """What CI tested, when `commit` is an untouched merge of this tool."""
        text = self.run("log", "-1", "--format=%T %P%n%B", commit)[1]
        tree, *parents = text.splitlines()[0].split()
        marked = re.search(rf"^{MARK}: (\w+) (\w+)$", text, re.M)
        if not marked or len(parents) != 2 or marked[2] != tree:
            return None
        # Two of them in a row, when main moved between the push and the merge.
        return marked[1] if marked[1] in (parents[0], self.tested(parents[0])) else None

    def newest_shared(self, one: str, two: str) -> str:
        return self.run("merge-base", one, two)[1]

    def tree(self, commit: str) -> str:
        return self.run("rev-parse", f"{commit}^{{tree}}")[1]

    def parent(self, commit: str) -> str:
        return self.run("rev-parse", f"{commit}^1")[1]

    def contains(self, commit: str, older: str) -> bool:
        return self.run("merge-base", "--is-ancestor", older, commit, ok=(0, 1))[0] == 0

    def merge(self, ours: str, theirs: str, base: str | None = None) -> str | None:
        """The tree of the merge, None on a conflict."""
        how = [f"--merge-base={base}"] if base else []
        code, out = self.run("merge-tree", "--write-tree", "--name-only", *how, ours, theirs, ok=(0, 1))
        return out.splitlines()[0] if code == 0 else None

    def commit(self, tree: str, parents: list[str], message: str = "content") -> str:
        flags = [x for p in parents for x in ("-p", p)]
        return self.run("commit-tree", tree, *flags, text=message)[1]

    def signature(self) -> str:
        return f"Signed-off-by: {self.run('config', 'user.name')[1]} <{self.run('config', 'user.email')[1]}>"

    def push(self, commit: str, branch: str) -> None:
        self.run("push", "-q", self.remote, f"{commit}:refs/heads/{branch}")


class Lander:
    def __init__(
        self,
        git: Git,
        api: Callable[..., Any] = gh,
        say: Callable[[str], None] = print,
        sleep: Callable[[float], None] = time.sleep,
        trailers: tuple[str, ...] = (),
    ) -> None:
        self.git, self.api, self.say, self.sleep, self.trailers = git, api, say, sleep, trailers

    # What is there

    def chain(self, numbers: list[int]) -> list[dict]:
        """The pull requests, each holding the one before it."""
        if len(set(numbers)) != len(numbers):
            raise Stop("a pull request is named twice")
        prs = [self.api(f"pulls/{n}") for n in numbers]
        for pr in prs:
            n = pr["number"]
            if pr["base"]["ref"] != "main":
                raise Stop(f"#{n} is not for main")
            if not pr["merged"] and pr["state"] != "open":
                raise Stop(f"#{n} is closed")
            if not pr["merged"] and pr["draft"]:
                raise Stop(f"#{n} is a draft")
            if self.git.fetch(f"refs/pull/{n}/head") != pr["head"]["sha"]:
                raise Stop(f"#{n}: somebody pushes to it right now")
            # An earlier try may have stopped after its push.
            pr["content"] = self.git.tested(pr["head"]["sha"]) or pr["head"]["sha"]
        if prs[-1]["merged"]:
            raise Stop("all of them landed already")
        merged = [pr["merged"] for pr in prs]
        if merged != sorted(merged, reverse=True):
            raise Stop("a later one landed before an earlier one")
        for before, after in zip(prs, prs[1:]):
            if not self.git.contains(after["content"], before["content"]):
                raise Stop(
                    f"#{after['number']} does not hold #{before['number']}: "
                    "land them one by one, or merge the first branch into the second"
                )
        return prs

    def checks(self, sha: str) -> dict[str, tuple[str, str | None]]:
        """Name of a check -> (status, conclusion)."""
        found: dict[str, tuple[str, str | None]] = {}
        newest: dict[str, int] = {}  # A name repeats: draft, ready, edited title.
        page = 1
        while True:
            answer = self.api(f"commits/{sha}/check-runs?per_page=100&page={page}")
            for c in answer["check_runs"]:
                if c["id"] > newest.get(c["name"], 0):
                    newest[c["name"]] = c["id"]
                    found[c["name"]] = (c["status"], c["conclusion"])
            if page * 100 >= answer["total_count"]:
                return found
            page += 1

    def verdict(self, prs: list[dict]) -> None:
        """Stops unless CI of the last one lets all of them land."""
        for pr in prs:
            if pr["merged"]:
                continue
            last = pr is prs[-1]
            # The runs first: one that starts in between then shows its checks.
            n, runs = pr["number"], self.runs(pr) if last else []
            checks = self.checks(pr["content"])
            # The push of an earlier try has stopped the heavy jobs of the
            # tested commit, and that alone makes a summary red.
            whole = last and pr["content"] == pr["head"]["sha"]
            bad = sorted(name for name, (_, end) in checks.items() if end in BAD and (whole or name not in SUMMARIES))
            if bad:
                raise Stop(f"#{n} failed: {', '.join(bad)}")
            for must in MUST if last else MUST[:1]:
                if not any(name.startswith(must) and end == "success" for name, (_, end) in checks.items()):
                    raise Stop(f"#{n}: no green {must} yet")
            if not last:
                continue
            open_ = sorted(
                name
                for name, (status, end) in checks.items()
                if QUICK.search(name) and (status != "completed" or end == "cancelled")
            )
            if open_:
                raise Stop(f"#{n} waits for {len(open_)} checks: {', '.join(open_[:4])}")
            # A run that waits for its turn has no checks to show yet.
            waiting = [
                r["name"]
                for r in runs
                if r["head_sha"] == pr["content"]
                and r["status"] in ("pending", "waiting", "requested")
                and r["name"] not in NOT_CHECKS
            ]
            if waiting:
                raise Stop(f"#{n} waits for {', '.join(waiting)}")

    def runs(self, pr: dict) -> list[dict]:
        """The unfinished CI runs of a pull request."""
        if (pr["head"]["repo"] or {}).get("full_name") != REPO:
            return []
        found = self.api(f"actions/runs?event=pull_request&per_page=100&branch={pr['head']['ref']}")
        return [
            r
            for r in found["workflow_runs"]
            if r["status"] != "completed" and r["head_repository"]["full_name"] == REPO
        ]

    def stop_runs(self, pr: dict, which: Callable[[str], bool]) -> None:
        for run in self.runs(pr):
            if not which(run["name"]):
                continue
            try:
                self.api(f"actions/runs/{run['id']}/cancel", "-X", "POST")
                self.say(f"#{pr['number']}: stopped {run['name']}")
            except Stop:
                pass  # It has just finished.

    # Landing

    def land(self, prs: list[dict], really: bool) -> None:
        main = self.git.main()
        first = prs[0]
        start = self.git.parent(first["merge_commit_sha"]) if first["merged"] else main
        before = start  # What the chain up to here makes of `start`.
        for pr in prs:
            n = pr["number"]
            if not self.git.contains(start, self.git.newest_shared(main, pr["content"])):
                # The branch took a newer main, with what landed before it.
                start = before = self.git.parent(pr["merge_commit_sha"]) if pr["merged"] else main
            tree = self.git.merge(start, pr["content"])
            if tree is None:
                raise Stop(f"#{n} conflicts with main: merge main into it")
            now = self.git.commit(tree, [start])
            if not pr["merged"]:
                if really:
                    main = self.merge(pr, before, now, last=pr is prs[-1])
                else:
                    want, direct = self.wanted(pr, main, before, now)
                    self.say(f"#{n} can land" + ("" if direct else ", with a merge commit"))
                    main = self.git.commit(want, [main])
            before = now

    def wanted(self, pr: dict, main: str, before: str, now: str) -> tuple[str, bool]:
        """What main becomes, and whether GitHub makes that of the branch as it is."""
        want = self.git.merge(main, now, base=before)
        if want is None:
            raise Stop(f"#{pr['number']} conflicts with what landed meanwhile: merge main into it")
        return want, self.git.merge(main, pr["head"]["sha"]) == want

    def update(self, pr: dict, tree: str, main: str) -> None:
        """Pushes the merge of main whose content is already known."""
        n = pr["number"]
        if (pr["head"]["repo"] or {}).get("full_name") != REPO:
            raise Stop(f"#{n} comes from a fork: merge main into it")
        head = pr["head"]["sha"]
        mark = f"{MARK}: {pr['content']} {tree}"
        text = "\n".join(["Merge main into the branch", "", mark, self.git.signature(), *self.trailers])
        commit = self.git.commit(tree, [head, main], text)
        self.git.push(commit, pr["head"]["ref"])
        for _ in range(20):
            if self.api(f"pulls/{n}")["head"]["sha"] == commit:
                pr["head"]["sha"] = commit
                return
            self.sleep(2)
        raise Stop(f"#{n}: GitHub does not show the pushed merge yet, run this again")

    def merge(self, pr: dict, before: str, now: str, last: bool) -> str:
        n, refused = pr["number"], ""
        for _ in range(12):
            # Every time: another computer may have landed something.
            main = self.git.main()
            want, direct = self.wanted(pr, main, before, now)
            if not direct:
                self.update(pr, want, main)
            try:
                self.api(
                    f"pulls/{n}/merge", "-X", "PUT", "-f", "merge_method=squash",
                    "-f", f"sha={pr['head']['sha']}", "-f", f"commit_title={pr['title']} (#{n})",
                )  # fmt: skip
            except Stop as e:  # GitHub may still be working out the new head.
                refused = str(e)
            state = self.api(f"pulls/{n}")
            if state["merged"]:
                break
            if state["head"]["sha"] != pr["head"]["sha"]:
                raise Stop(f"#{n}: somebody pushed to it")
            self.sleep(3)
        else:
            raise Stop(f"#{n} not merged, run this again: {refused}")
        main, commit = self.git.main(), state["merge_commit_sha"]
        self.say(f"#{n} landed as {commit[:9]}")
        # The run of the last one covers the others; main covers the last one.
        self.stop_runs(pr, ON_MAIN.__contains__ if last else lambda name: True)
        if self.git.tree(commit) != self.git.merge(self.git.parent(commit), now, base=before):
            raise Stop(
                f"#{n}: main is not what CI tested. Something landed at the same moment "
                f"and may be undone: compare {commit[:9]} with the commit before it"
            )
        return main


def main(argv: list[str] | None = None) -> int:
    about = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    about.add_argument("pr", type=int, nargs="+", help="numbers in landing order; CI of the last one counts")
    how = about.add_mutually_exclusive_group()
    how.add_argument("--yes", action="store_true", help="land them (default: only check)")
    how.add_argument("--only-last", action="store_true", help="stop the CI runs of all but the last")
    about.add_argument("--trailer", action="append", default=[], help="extra line of a merge commit")
    args = about.parse_args(argv)
    lander = Lander(Git(), trailers=tuple(args.trailer))
    try:
        prs = lander.chain(args.pr)
        if args.only_last:
            for pr in prs[:-1]:
                if not pr["merged"]:
                    lander.stop_runs(pr, lambda name: name not in CHEAP_WORKFLOWS)
            return 0
        lander.verdict(prs)
        lander.land(prs, really=args.yes)
    except Stop as e:
        print(f"stopped: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
