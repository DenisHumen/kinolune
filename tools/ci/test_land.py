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
        # By number: name -> state, or a list of (id, name, status, conclusion).
        self.checks: dict[int, dict[str, tuple[str, str | None]] | list[tuple]] = {}
        self.runs: list[dict] = []
        self.stopped: list[str] = []
        self.before_merge = lambda number: None
        self.refusals: dict[int, int] = {}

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
            # Only what was opened has been tested, not what the tool pushed.
            number = next((n for n, sha in self.seen.items() if sha == rest.split("/")[0]), None)
            checks = self.checks.get(number, [])
            if isinstance(checks, dict):
                checks = [(i, k, a, b) for i, (k, (a, b)) in enumerate(checks.items(), 1)]
            runs = [dict(zip(("id", "name", "status", "conclusion"), c)) for c in checks]
            return {"total_count": len(runs), "check_runs": runs}
        if path.startswith("actions/runs?"):
            branch = path.split("branch=")[1]
            return {"workflow_runs": [dict(r) for r in self.runs if r["branch"] == branch and r["id"] not in self.stopped]}
        if what == "actions":
            self.stopped.append(path.split("/")[2])
            return None
        number = int(rest.split("/")[0])
        if not rest.endswith("/merge"):
            return self.pull(number)
        if self.refusals.get(number):
            self.refusals[number] -= 1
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
        subprocess.run(["git", "init", "-q", "--template=", "--bare", "-b", "main", str(bare)], check=True)
        subprocess.run(["git", "init", "-q", "--template=", "-b", "main", str(self.work)], check=True)
        for where in (self.work, bare):
            for key, value in (("user.name", "T"), ("user.email", "t@example.com"), ("commit.gpgsign", "false"), ("core.fsync", "none")):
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
        self.git.run("checkout", "-q", "-B", "other", self.git.main())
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

        def only_two(pr: dict, *args, **more) -> str:
            if pr["number"] == 3:
                raise land.Stop("the network is gone")
            return merge(pr, *args, **more)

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
        self.hub.refusals = {1: 2, 2: 1}
        self.land(1, 2, 3)
        self.assertTrue(self.hub.prs[3]["merged"])

    def test_a_push_during_the_landing_stops(self) -> None:
        self.chain()
        prs = self.lander.chain([1, 2, 3])
        self.hub.git.run("update-ref", "refs/heads/one", self.hub.ref("three"))
        with self.assertRaisesRegex(land.Stop, "somebody pushed"):
            self.lander.land(prs, True)
        self.assertFalse(self.hub.prs[1]["merged"])

    def test_a_revert_elsewhere_is_not_undone(self) -> None:
        self.save("one", {"a": "1\n2\none\n4\n5\n"}, "main")
        self.save("two", {"two": "x\n"}, "one")
        self.hub.open(1, "one")
        self.land(1)
        self.elsewhere({"b": "bad\n"})
        self.git.run("checkout", "-q", "two")
        self.git.run("merge", "-q", "-m", "take main", "other")
        self.git.run("push", "-q", "origin", "two")
        self.hub.open(2, "two")
        self.elsewhere({"b": "b\n"}, "revert")
        self.land(1, 2)
        self.assertEqual((self.on_main("b"), self.on_main("two")), ("b", "x"))

    def test_a_solved_conflict_lands_with_the_same_list(self) -> None:
        self.chain()
        prs = self.lander.chain([1])
        self.lander.land(prs, True)
        self.elsewhere({"a": "1\n2\nother\n4\n5\n"})
        self.refused("what landed meanwhile", 1, 2)
        self.git.run("checkout", "-q", "two")
        self.git.run("merge", "-q", "-m", "take main", "other", ok=(0, 1))
        self.save("two", {"a": "1\n2\nsolved\n4\n5\n"})
        self.hub.open(2, "two")
        self.land(1, 2)
        self.assertEqual(self.on_main("a"), "1\n2\nsolved\n4\n5")

    def test_a_solved_chain_goes_on_after_a_stop(self) -> None:
        for revert in (True, False):
            with self.subTest(revert=revert):
                self.setUp()
                self.save("one", {"b": "one\n"}, "main")
                self.save("two", {"a": "1\n2\ntwo\n4\n5\n"}, "one")
                self.hub.open(1, "one")
                self.land(1)
                self.elsewhere({"a": "1\n2\nother\n4\n5\n"})
                self.git.run("checkout", "-q", "two")
                self.git.run("merge", "-q", "-m", "take main", "other", ok=(0, 1))
                self.save("two", {"a": "1\n2\nsolved\n4\n5\n"})
                last = {"three": "x\n"} if revert else {"a": "1\n2\nlast\n4\n5\n"}
                self.save("three", last, "two")
                self.hub.open(2, "two")
                self.hub.open(3, "three")
                self.hub.refusals = {3: 99}
                self.refused("#3 not merged", 1, 2, 3)
                self.hub.refusals = {}
                if revert:
                    self.elsewhere({"a": "1\n2\nother\n4\n5\n"}, "revert")
                self.land(1, 2, 3)
                self.assertEqual(self.on_main("a").split()[2], "other" if revert else "last")

    def test_a_revert_just_before_the_merge_is_kept(self) -> None:
        self.save("one", {"b": "one\n"}, "main")
        self.save("two", {"two": "x\n"}, "one")
        self.hub.open(1, "one")
        self.hub.open(2, "two")
        sleeps = []

        def sleep(seconds: float) -> None:
            if not sleeps:
                self.elsewhere({"b": "b\n"}, "revert")
            sleeps.append(seconds)

        self.lander.sleep, self.hub.refusals = sleep, {2: 1}
        self.land(1, 2)
        self.assertEqual((self.on_main("b"), self.on_main("two")), ("b", "x"))

    def test_a_stop_after_the_push_needs_no_new_run(self) -> None:
        for number in (2, 3):
            with self.subTest(number):
                self.setUp()
                self.chain()
                self.hub.refusals = {number: 99}
                self.refused(f"#{number} not merged, run this again", 1, 2, 3)
                self.assertTrue(self.hub.pushed(number))
                # The push has stopped the heavy jobs that still ran.
                self.hub.checks[number] = {**GREEN, "nextest": ("completed", "cancelled"), "all-green": ("completed", "failure")}
                self.elsewhere({"b": "later\n"})
                self.refused(f"#{number} not merged", 1, 2, 3)
                self.hub.refusals = {}
                self.land(1, 2, 3)
                self.assertEqual((self.on_main("a"), self.on_main("b")), ("1\n2\nthree\n4\n5", "later"))

    def test_work_on_top_of_a_pushed_merge_is_not_dropped(self) -> None:
        self.chain()
        self.hub.refusals = {3: 99}
        self.refused("#3 not merged", 1, 2, 3)
        self.git.fetch("refs/heads/three")
        self.save("three", {"b": "more\n"}, self.hub.ref("three"))
        self.hub.refusals = {}
        self.refused("#3: no green DCO", 1, 2, 3)

    def test_another_fetch_does_not_get_in_between(self) -> None:
        self.save("evil", {"evil": "x\n"}, "main")
        self.chain()
        run = self.git.run

        def busy(*args: str, **more):
            answer = run(*args, **more)
            if args[0] == "fetch":
                run("fetch", "-q", "origin", "evil")
            return answer

        self.git.run = busy
        self.land(1, 2, 3)
        self.assertEqual(self.hub.git.run("ls-tree", "--name-only", "main")[1].split(), ["a", "b", "two"])

    # What must be green

    def test_the_last_one_must_be_green(self) -> None:
        self.chain()
        for name, state, why in (
            ("check (app)", ("in_progress", None), "waits for 1 checks: check"),
            ("Discover Flutter projects", ("queued", None), "waits for 1 checks: Discover"),
            ("clippy", ("completed", "cancelled"), "waits for 1 checks: clippy"),
            ("bindings", ("in_progress", None), "waits for 1 checks: bindings"),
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

    def test_the_newest_check_of_a_name_counts(self) -> None:
        self.chain()
        green = [(i, name, *state) for i, (name, state) in enumerate(GREEN.items(), 1)]
        for old, new, why in (
            (("completed", "skipped"), ("completed", "failure"), "failed: rustfmt"),
            (("completed", "success"), ("queued", None), "waits for 1 checks: rustfmt"),
        ):
            for order in (1, -1):
                pair = [(90, "rustfmt", *old), (91, "rustfmt", *new)]
                self.hub.checks[3] = green + pair[::order]
                self.refused(why, 1, 2, 3)
        self.hub.checks[3] = [(91, "rustfmt", "completed", "success"), (90, "rustfmt", "completed", "cancelled"), *green]
        self.land(1, 2, 3)

    def test_a_run_without_checks_yet_holds_it(self) -> None:
        self.chain()
        self.run_of("three", "7", "Rust", "pending", self.hub.prs[3]["head"]["sha"])
        self.refused("waits for Rust", 1, 2, 3)
        self.hub.runs[0]["name"] = "Progress page"
        self.land(1, 2, 3)

    def test_the_others_need_their_sign_off_and_no_real_failure(self) -> None:
        self.chain()
        self.hub.checks[2] = {"DCO sign-off": ("completed", "success"), "clippy": ("completed", "failure")}
        self.refused("#2 failed: clippy", 1, 2, 3)
        self.hub.checks[2] = {}
        self.refused("#2: no green DCO", 1, 2, 3)

    def test_a_run_that_starts_while_looking_holds_it(self) -> None:
        self.chain()
        self.run_of("three", "7", "Rust", "pending", self.hub.prs[3]["head"]["sha"])
        checks = self.lander.checks

        def starts(sha: str) -> dict:
            found = checks(sha)
            if sha == self.hub.seen[3]:
                self.hub.runs[0]["status"] = "in_progress"
            return found

        self.lander.checks = starts
        self.refused("waits for Rust", 1, 2, 3)

    def test_no_answer_is_a_stop(self) -> None:
        with self.assertRaisesRegex(land.Stop, "no answer in 0 s"):
            land.run_tool(["sleep", "5"], timeout=0)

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
        self.run_of("three", "9", "Flutter")
        self.run_of("three", "10", "Server")
        self.land(1, 2, 3)
        self.assertEqual(self.hub.stopped, ["5", "9"])

    def test_only_the_last_keeps_its_runs(self) -> None:
        self.chain()
        for number, (branch, name) in enumerate((("one", "Flutter"), ("two", "DCO"), ("two", "Rust"), ("three", "Flutter"))):
            self.run_of(branch, str(number), name)
        for pr in self.lander.chain([1, 2, 3])[:-1]:
            self.lander.stop_runs(pr, lambda name: name not in land.CHEAP_WORKFLOWS)
        self.assertEqual(self.hub.stopped, ["0", "2"])


if __name__ == "__main__":
    unittest.main()
