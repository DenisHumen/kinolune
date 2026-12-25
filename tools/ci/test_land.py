# SPDX-License-Identifier: MPL-2.0
"""Tests for land.py. Run: python3 -m unittest tools/ci/test_land.py

A real git remote with a small stand-in for GitHub, so that the merges are real."""

from __future__ import annotations

import pathlib
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import land  # noqa: E402

GREEN = {
    name: ("completed", "success")
    for name in ("DCO sign-off, PR title, task", "Hygiene", "links", "check (app)", "clippy", "Discover Flutter projects")
}


class GitHub:
    """Pull requests of a bare repository; merges by squash like GitHub."""

    def __init__(self, bare: pathlib.Path) -> None:
        self.git = land.Git(str(bare))
        self.prs: dict[int, dict] = {}
        self.checks: dict[int, dict[str, tuple[str, str | None]]] = {}
        self.runs: list[dict] = []
        self.stopped: list[str] = []
        self.before_merge = lambda number: None
        self.refusals = 0

    def ref(self, name: str) -> str:
        return self.git.run("rev-parse", name)[1]

    def open(self, number: int, branch: str) -> None:
        self.prs[number] = {
            "number": number, "title": f"fix(ci): change {number}", "state": "open", "draft": False,
            "merged": False, "merge_commit_sha": None, "base": {"ref": "main"},
            "head": {"ref": branch, "sha": "", "repo": {"full_name": land.REPO}},
        }  # fmt: skip
        self.checks[number] = dict(GREEN)
        self.seen: dict[int, str] = getattr(self, "seen", {})
        self.pull(number)
        self.seen[number] = self.prs[number]["head"]["sha"]

    def pull(self, number: int) -> dict:
        pr = self.prs[number]
        if not pr["merged"]:
            pr["head"]["sha"] = self.ref(f"refs/heads/{pr['head']['ref']}")
            self.git.run("update-ref", f"refs/pull/{number}/head", pr["head"]["sha"])
        return {**pr, "head": dict(pr["head"])}

    def pushed(self, number: int) -> bool:
        return self.prs[number]["head"]["sha"] != self.seen[number]

    def __call__(self, path: str, *args: str):
        what, _, rest = path.partition("/")
        if what == "commits":
            number = next(n for n, p in self.prs.items() if p["head"]["sha"] == rest.split("/")[0])
            runs = [{"name": k, "status": a, "conclusion": b} for k, (a, b) in self.checks[number].items()]
            return {"total_count": len(runs), "check_runs": runs}
        if path.startswith("actions/runs?"):
            branch = path.split("branch=")[1]
            return {"workflow_runs": [r for r in self.runs if r["branch"] == branch and r["id"] not in self.stopped]}
        if what == "actions":
            self.stopped.append(path.split("/")[2])
            return None
        number = int(rest.split("/")[0])
        if not rest.endswith("/merge"):
            return self.pull(number)
        if self.refusals:
            self.refusals -= 1
            raise land.Stop("Base branch was modified")
        self.before_merge(number)
        pr, sent = self.pull(number), dict(a.split("=", 1) for a in args if "=" in a)
        main = self.ref("refs/heads/main")
        tree = self.git.merge(main, pr["head"]["sha"])
        if sent["sha"] != pr["head"]["sha"] or tree is None:
            raise land.Stop("not mergeable")
        commit = self.git.commit(tree, [main], sent["commit_title"])
        self.git.run("update-ref", "refs/heads/main", commit)
        self.prs[number].update(merged=True, state="closed", merge_commit_sha=commit)
        return {"merged": True}


class Landing(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = pathlib.Path(folder.name)
        self.work, bare = root / "work", root / "bare.git"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.work)], check=True)
        for where in (self.work, bare):
            for key, value in (("user.name", "T"), ("user.email", "t@example.com"), ("commit.gpgsign", "false")):
                subprocess.run(["git", "-C", str(where), "config", key, value], check=True)
        self.git = land.Git(str(self.work))
        self.git.run("remote", "add", "origin", str(bare))
        self.hub = GitHub(bare)
        self.said: list[str] = []
        self.save("main", {"a": "1\n2\n3\n4\n5\n", "b": "b\n"})
        self.lander = land.Lander(self.git, self.hub, self.said.append, lambda s: None, ("Co-Authored-By: A <a@example.com>",))

    def save(self, branch: str, files: dict[str, str], start: str | None = None) -> str:
        if start:
            self.git.run("checkout", "-q", "-B", branch, start)
        for name, text in files.items():
            (self.work / name).write_text(text)
        self.git.run("add", "-A")
        self.git.run("commit", "-q", "-m", f"change {branch}")
        self.git.run("push", "-q", "origin", f"HEAD:refs/heads/{branch}")
        return self.git.run("rev-parse", "HEAD")[1]

    def chain(self) -> None:
        """Three pull requests that change the same line one after another."""
        self.save("one", {"a": "1\n2\none\n4\n5\n"}, "main")
        self.save("two", {"a": "1\n2\ntwo\n4\n5\n", "two": "x\n"}, "one")
        self.save("three", {"a": "1\n2\nthree\n4\n5\n"}, "two")
        for n, branch in enumerate(("one", "two", "three"), 1):
            self.hub.open(n, branch)

    def elsewhere(self, files: dict[str, str], message: str = "elsewhere") -> None:
        """Another computer lands something."""
        self.git.fetch("refs/heads/main")
        self.git.run("checkout", "-q", "-B", "other", "FETCH_HEAD")
        for name, text in files.items():
            (self.work / name).write_text(text)
        self.git.run("add", "-A")
        self.git.run("commit", "-q", "-m", message)
        self.git.run("push", "-q", "origin", "HEAD:refs/heads/main")

    def land(self, *numbers: int, really: bool = True) -> None:
        prs = self.lander.chain(list(numbers))
        self.lander.verdict(prs)
        self.lander.land(prs, really)

    def on_main(self, name: str) -> str:
        return self.hub.git.run("show", f"main:{name}")[1]

    def refused(self, why: str, *numbers: int) -> None:
        with self.assertRaisesRegex(land.Stop, why):
            self.land(*numbers)

    # One pull request

    def test_a_green_one_lands_though_main_moved(self) -> None:
        self.save("one", {"b": "new\n"}, "main")
        self.hub.open(1, "one")
        self.elsewhere({"a": "0\n"})
        self.land(1)
        self.assertEqual((self.on_main("a"), self.on_main("b")), ("0", "new"))
        self.assertFalse(self.hub.pushed(1))
        self.assertEqual(self.hub.git.run("log", "-1", "--format=%s", "main")[1], "fix(ci): change 1 (#1)")

    def test_a_conflict_with_main_stops(self) -> None:
        self.save("one", {"b": "new\n"}, "main")
        self.hub.open(1, "one")
        self.elsewhere({"b": "other\n"})
        self.refused("conflicts with main", 1)
        self.assertEqual(self.on_main("b"), "other")

    # A chain

    def test_a_chain_lands_after_one_run(self) -> None:
        self.chain()
        self.hub.checks[1] = self.hub.checks[2] = {
            "DCO sign-off": ("completed", "success"),
            "check (app)": ("completed", "cancelled"),
            "flutter-green": ("completed", "failure"),
        }
        tested = self.hub.ref("three^{tree}")
        self.land(1, 2, 3)
        self.assertEqual(self.hub.ref("main^{tree}"), tested)
        subjects = self.hub.git.run("log", "-3", "--format=%s", "main")[1].splitlines()
        self.assertEqual(subjects, [f"fix(ci): change {n} (#{n})" for n in (3, 2, 1)])
        # Each commit on main is the change of its own pull request.
        self.assertEqual(self.hub.ref("main~1^{tree}"), self.hub.ref("refs/heads/two^{tree}"))
        # The first needs no push; the pushes of the others are signed merges.
        self.assertEqual([self.hub.pushed(n) for n in (1, 2, 3)], [False, True, True])
        text = self.hub.git.run("log", "-1", "--format=%B", "two")[1]
        self.assertIn("Signed-off-by: T <t@example.com>\nCo-Authored-By: A", text)

    def test_what_landed_meanwhile_is_kept(self) -> None:
        self.chain()
        self.hub.before_merge = lambda n: self.elsewhere({"b": f"during {n}\n"}) if n in (1, 2) else None
        self.land(1, 2, 3)
        self.assertEqual((self.on_main("a"), self.on_main("b")), ("1\n2\nthree\n4\n5", "during 2"))

    def test_a_conflict_meanwhile_stops_the_rest(self) -> None:
        self.chain()
        land_one = self.hub.__call__

        def api(path: str, *args: str):
            answer = land_one(path, *args)
            if path == "pulls/1/merge":
                self.elsewhere({"a": "1\n2\nother\n4\n5\n"})
            return answer

        self.lander.api = api
        self.refused("what landed meanwhile", 1, 2, 3)
        self.assertEqual(self.on_main("a"), "1\n2\nother\n4\n5")
        self.assertFalse(self.hub.prs[2]["merged"])

    def test_it_goes_on_where_it_stopped(self) -> None:
        self.chain()
        merge = self.lander.merge

        def only_two(pr: dict, before: str, now: str) -> str:
            if pr["number"] == 3:
                raise land.Stop("the network is gone")
            return merge(pr, before, now)

        self.lander.merge = only_two
        self.refused("network", 1, 2, 3)
        self.elsewhere({"b": "later\n"})
        self.lander.merge = merge
        self.land(1, 2, 3)
        self.assertEqual((self.on_main("a"), self.on_main("b")), ("1\n2\nthree\n4\n5", "later"))

    def test_checking_changes_nothing(self) -> None:
        self.chain()
        main = self.hub.ref("main")
        self.land(1, 2, 3, really=False)
        self.assertEqual(self.said, ["#1 can land", "#2 can land, with a merge commit", "#3 can land, with a merge commit"])
        self.assertEqual(self.hub.ref("main"), main)
        self.assertFalse(any(self.hub.pushed(n) for n in (1, 2, 3)))

    def test_a_refusal_for_a_moment_is_tried_again(self) -> None:
        self.chain()
        self.hub.refusals = 2
        self.land(1, 2, 3)
        self.assertTrue(self.hub.prs[3]["merged"])

    def test_main_that_was_not_tested_stops(self) -> None:
        self.chain()
        pull = self.hub.pull

        def extra(number: int) -> dict:
            """GitHub merges something else than the pull request."""
            if number == 1 and self.hub.ref("one") == self.hub.seen[1] and self.sneak:
                self.sneak = False
                self.hub.git.run("update-ref", "refs/heads/one", self.hub.ref("three"))
            return pull(number)

        self.sneak = False
        self.hub.pull = extra
        prs = self.lander.chain([1, 2, 3])
        self.sneak = True
        with self.assertRaises(land.Stop):
            self.lander.land(prs, True)
        self.assertFalse(self.hub.prs[1]["merged"])

    # What must be green

    def test_the_last_one_must_be_green(self) -> None:
        self.chain()
        for name, state, why in (
            ("check (app)", ("in_progress", None), "waits for 1 checks: check"),
            ("Discover Flutter projects", ("queued", None), "waits for 1 checks: Discover"),
            ("clippy", ("completed", "cancelled"), "waits for 1 checks: clippy"),
            ("Hygiene", ("queued", None), "no green Hygiene"),
            ("nextest", ("completed", "failure"), "failed: nextest"),
            ("flutter-green", ("completed", "failure"), "failed: flutter-green"),
        ):
            with self.subTest(name):
                self.hub.checks[3] = {**GREEN, name: state}
                self.refused(why, 1, 2, 3)
        self.assertFalse(self.hub.prs[1]["merged"])

    def test_heavy_tests_do_not_hold_it(self) -> None:
        self.chain()
        self.hub.checks[3]["app tests (full 1/3)"] = ("queued", None)
        self.land(1, 2, 3)

    def test_a_run_without_checks_yet_holds_it(self) -> None:
        self.chain()
        self.run_of("three", "7", "Rust", "pending", self.hub.prs[3]["head"]["sha"])
        self.refused("waits for Rust", 1, 2, 3)

    def test_the_others_need_their_sign_off_and_no_real_failure(self) -> None:
        self.chain()
        self.hub.checks[2] = {"DCO sign-off": ("completed", "success"), "clippy": ("completed", "failure")}
        self.refused("#2 failed: clippy", 1, 2, 3)
        self.hub.checks[2] = {}
        self.refused("#2: no green DCO", 1, 2, 3)

    # What is no chain

    def test_wrong_lists_are_refused(self) -> None:
        self.chain()
        self.save("lone", {"b": "x\n"}, "main")
        self.hub.open(4, "lone")
        self.refused("#4 does not hold #1", 1, 4)
        self.refused("#1 does not hold #2", 2, 1)
        self.refused("named twice", 1, 1)
        self.hub.prs[2]["draft"] = True
        self.refused("#2 is a draft", 1, 2, 3)
        self.hub.prs[2].update(draft=False, state="closed")
        self.refused("#2 is closed", 1, 2, 3)

    # CI runs

    def run_of(self, branch: str, number: str, name: str, status: str = "queued", sha: str = "") -> None:
        self.hub.runs.append({
            "id": number, "name": name, "status": status, "branch": branch, "head_sha": sha,
            "head_repository": {"full_name": land.REPO},
        })  # fmt: skip

    def test_runs_of_what_landed_are_stopped(self) -> None:
        self.chain()
        self.run_of("two", "5", "Flutter")
        self.run_of("other", "6", "Flutter")
        self.run_of("two", "8", "Rust", "completed")
        self.land(1, 2, 3)
        self.assertEqual(self.hub.stopped, ["5"])

    def test_only_the_last_keeps_its_runs(self) -> None:
        self.chain()
        for number, (branch, name) in enumerate((("one", "Flutter"), ("two", "DCO"), ("two", "Rust"), ("three", "Flutter"))):
            self.run_of(branch, str(number), name)
        for pr in self.lander.chain([1, 2, 3])[:-1]:
            self.lander.stop_runs(pr, keep=land.CHEAP_WORKFLOWS)
        self.assertEqual(self.hub.stopped, ["0", "2"])


if __name__ == "__main__":
    unittest.main()
