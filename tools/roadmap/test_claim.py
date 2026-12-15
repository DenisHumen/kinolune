# SPDX-License-Identifier: MPL-2.0
"""Unit tests for `roadmap.py claim` (REPO-016): no real git or gh."""

import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr
from pathlib import Path

import claim
import roadmap
from test_roadmap import section, task

ROADMAP = (
    section("REPO", task("REPO-001", mark="x"), task("REPO-002", "REPO-001", title="Add roadmap claim tool"),
            task("REPO-003", "REPO-002"), task("REPO-004", title="(owner) Decide"),
            task("REPO-005", title="Thing (blocked: REPO-003)"))
    + section("BUG", task("BUG-001", title="[P1] Crash on start"))
)


class FakeRun:
    """Records commands; answers read-only ones from canned data."""

    def __init__(self, prs=(), prs_after=None, heads="", fail=None, tmp="/nonexistent",
                 wt_head="main"):
        self.calls = []
        self.prs = list(prs)
        self.prs_after = prs_after
        self.heads = heads
        self.fail = fail
        self.tmp = tmp
        self.pr_lists = 0
        self.wt_head = wt_head

    def __call__(self, cmd, input=None):
        self.calls.append((cmd, input))
        if self.fail and self.fail(cmd):
            raise claim.CommandError(cmd, 1, "boom")
        if cmd[:2] == ["git", "rev-parse"]:
            return f"{self.tmp}/.git\n"
        if cmd[:1] == ["git"] and cmd[3:5] == ["rev-parse", "--abbrev-ref"]:
            return self.wt_head + "\n"
        if cmd[:2] == ["git", "show"]:
            return ROADMAP
        if cmd[:2] == ["git", "ls-remote"]:
            return self.heads
        if cmd[:3] == ["gh", "pr", "list"]:
            self.pr_lists += 1
            if self.pr_lists > 1 and self.prs_after is not None:
                return json.dumps(self.prs_after)
            return json.dumps(self.prs)
        if cmd[:3] == ["gh", "pr", "create"]:
            return "https://github.com/o/r/pull/42\n"
        return ""

    def mutating(self):
        return [c for c, _ in self.calls
                if c[:3] == ["git", "worktree", "add"] or "commit" in c or "push" in c
                or c[:3] == ["gh", "pr", "create"]]


def args(id_="REPO-002", **kw):
    base = dict(id=id_, slug=None, type=None, scope=None, summary=None, worktree=None,
                trailer=None, file=None, dry_run=False)
    base.update(kw)
    return type("Args", (), base)()


def run_claim(fake, **kw):
    out, err = io.StringIO(), io.StringIO()
    code = claim.claim(args(**kw), run=fake, out=out, err=err)
    return code, out.getvalue(), err.getvalue()


class RefusalTest(unittest.TestCase):
    def setUp(self):
        self.tasks = roadmap.parse(ROADMAP)

    def test_states(self):
        r = lambda i: claim.refusal(i, self.tasks)  # noqa: E731
        self.assertIsNone(r("REPO-002"))
        self.assertIn("already done", r("REPO-001"))
        self.assertIn("open deps: REPO-002", r("REPO-003"))
        self.assertIn("(owner)", r("REPO-004"))
        self.assertIn("blocked by REPO-003", r("REPO-005"))
        self.assertIn("not in", r("REPO-999"))

    def test_branch_names_task(self):
        self.assertTrue(claim.branch_names_task("feat/REPO-002-x", "REPO-002"))
        self.assertTrue(claim.branch_names_task("fix/repo-002", "REPO-002"))
        self.assertFalse(claim.branch_names_task("feat/REPO-0021-x", "REPO-002"))
        self.assertFalse(claim.branch_names_task("REPO-002-x", "REPO-002"))
        self.assertFalse(claim.branch_names_task("feat/PLAY-REPO-002-x", "REPO-002"))

    def test_default_slug_and_type(self):
        self.assertEqual(claim.default_slug("Инструменты ROADMAP: `just roadmap lint` [cloud]"),
                         "roadmap-just-roadmap-lint")
        self.assertEqual(claim.default_slug("Только кириллица"), "work")
        self.assertEqual(claim.default_slug("[P1] Crash on start"), "crash-on-start")
        self.assertEqual(claim.default_slug("[P2] Windows: после BUG-025"), "windows-bug-025")
        self.assertEqual(claim.default_type("BUG-001"), "fix")
        self.assertIsNone(claim.default_scope("BUG-001"))
        self.assertEqual(claim.default_scope("PLAY-AND-001"), "play-and")


class ClaimTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def fake(self, **kw):
        return FakeRun(tmp=self.tmp, **kw)

    def test_claims_in_order(self):
        fake = self.fake()
        code, out, err = run_claim(fake, trailer=["Co-Authored-By: A <a@example.invalid>"])
        self.assertEqual(code, claim.EXIT_OK, err)
        wt = str(Path(self.tmp) / ".claude" / "worktrees" / "REPO-002")
        branch = "feat/REPO-002-add-roadmap-claim-tool"
        cmds = fake.mutating()
        self.assertEqual(cmds[0], ["git", "worktree", "add", wt, "-b", branch, "origin/main"])
        self.assertEqual(cmds[1][:6], ["git", "-C", wt, "commit", "-q", "-s"])
        self.assertIn("--allow-empty", cmds[1])
        msg = cmds[1][cmds[1].index("-m") + 1]
        self.assertTrue(msg.startswith("chore: claim [REPO-002]\n"))
        self.assertIn("\nCo-Authored-By: A <a@example.invalid>", msg)
        self.assertEqual(cmds[2], ["git", "-C", wt, "push", "-u", "origin", branch])
        create = cmds[3]
        self.assertIn("--draft", create)
        self.assertEqual(create[create.index("--title") + 1],
                         "feat(repo): add roadmap claim tool [REPO-002]")
        body = next(i for c, i in fake.calls if c[:3] == ["gh", "pr", "create"])
        self.assertIn("Заявка", body)
        # Fetch and checks happen before anything is changed.
        first_mutation = fake.calls.index((cmds[0], None))
        self.assertIn(["git", "fetch", "-q", "origin"], [c for c, _ in fake.calls[:first_mutation]])
        self.assertIn("pull/42", out)

    def test_dry_run_changes_nothing(self):
        fake = self.fake()
        code, out, _ = run_claim(fake, dry_run=True, slug="claim", summary="claim tool")
        self.assertEqual(code, claim.EXIT_OK)
        self.assertEqual(fake.mutating(), [])
        self.assertIn("feat/REPO-002-claim", out)
        self.assertIn("'feat(repo): claim tool [REPO-002]'", out)

    def test_refuses_on_roadmap_state(self):
        for id_ in ("REPO-001", "REPO-003", "REPO-004", "REPO-005"):
            fake = self.fake()
            code, _, err = run_claim(fake, id_=id_)
            self.assertEqual(code, claim.EXIT_REFUSED, id_)
            self.assertIn("claim refused", err)
            self.assertEqual(fake.mutating(), [], id_)

    def test_refuses_when_pr_open(self):
        for pr in ({"number": 7, "title": "feat(repo): x [REPO-002]", "headRefName": "a/b"},
                   {"number": 8, "title": "no id", "headRefName": "feat/REPO-002-other"}):
            fake = self.fake(prs=[pr])
            code, _, err = run_claim(fake)
            self.assertEqual(code, claim.EXIT_REFUSED)
            self.assertIn(f"PR #{pr['number']}", err)
            self.assertEqual(fake.mutating(), [])

    def test_refuses_when_remote_branch_exists(self):
        fake = self.fake(heads="abc\trefs/heads/main\ndef\trefs/heads/fix/REPO-002-old\n")
        code, _, err = run_claim(fake)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("fix/REPO-002-old", err)
        self.assertEqual(fake.mutating(), [])

    def test_refuses_existing_worktree_and_bad_slug(self):
        fake = self.fake()
        code, _, err = run_claim(fake, worktree=self.tmp)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("worktree path exists", err)
        code, _, err = run_claim(self.fake(), slug="Bad Slug")
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("bad slug", err)

    def test_bug_needs_scope(self):
        code, _, err = run_claim(self.fake(), id_="BUG-001", dry_run=True)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("--scope", err)
        fake = self.fake()
        code, out, _ = run_claim(fake, id_="bug-001", scope="lib", slug="crash", dry_run=True)
        self.assertEqual(code, claim.EXIT_OK)
        self.assertIn("fix/BUG-001-crash", out)
        code, out, _ = run_claim(self.fake(), id_="BUG-001", scope="lib", dry_run=True)
        # The [P1] marker stays out of the slug. Check the branch itself: the
        # temp folder in `out` may contain "p1" by chance (`/tmp/tmp1…`).
        self.assertIn("-b fix/BUG-001-crash-on-start origin/main", out)
        self.assertNotIn("-p1", out)

    def test_lost_race(self):
        other = {"number": 41, "title": "feat(repo): y [REPO-002]", "headRefName": "feat/REPO-002-y"}
        ours = {"number": 42, "title": "feat(repo): x [REPO-002]", "headRefName": "feat/REPO-002-x"}
        code, _, err = run_claim(self.fake(prs_after=[ours, other]))
        self.assertEqual(code, claim.EXIT_RACE)
        self.assertIn("#41", err)
        code, _, _ = run_claim(self.fake(prs_after=[ours]))
        self.assertEqual(code, claim.EXIT_OK)

    def test_command_failure_stops(self):
        fake = self.fake(fail=lambda c: "push" in c)
        code, _, err = run_claim(fake)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("claim failed", err)
        self.assertFalse(any(c[:3] == ["gh", "pr", "create"] for c, _ in fake.calls))

    def test_pr_create_failure_then_rerun_resumes(self):
        branch = "feat/REPO-002-add-roadmap-claim-tool"
        wt = Path(self.tmp) / ".claude" / "worktrees" / "REPO-002"
        fake = self.fake(fail=lambda c: c[:3] == ["gh", "pr", "create"])
        code, _, err = run_claim(fake)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("run the same claim command again", err)
        self.assertIn(f"git push origin --delete {branch}", err)
        # State after the failure: branch on origin, worktree on that branch.
        wt.mkdir(parents=True)
        heads = f"abc\trefs/heads/main\ndef\trefs/heads/{branch}\n"
        fake = self.fake(heads=heads, wt_head=branch)
        code, out, err = run_claim(fake)
        self.assertEqual(code, claim.EXIT_OK, err)
        self.assertIn("resuming", out)
        cmds = fake.mutating()
        self.assertEqual([c[:3] for c in cmds], [["gh", "pr", "create"]])
        # Worktree removed meanwhile: it is recreated from the pushed branch.
        wt.rmdir()
        fake = self.fake(heads=heads)
        code, _, err = run_claim(fake)
        self.assertEqual(code, claim.EXIT_OK, err)
        self.assertEqual(fake.mutating()[0],
                         ["git", "worktree", "add", "-B", branch, str(wt), f"origin/{branch}"])
        self.assertEqual(len(fake.mutating()), 2)

    def test_resume_refuses_foreign_worktree_and_other_slug(self):
        branch = "feat/REPO-002-add-roadmap-claim-tool"
        heads = f"def\trefs/heads/{branch}\n"
        wt = Path(self.tmp) / ".claude" / "worktrees" / "REPO-002"
        wt.mkdir(parents=True)
        fake = self.fake(heads=heads, wt_head="feat/OTHER-1-x")
        code, _, err = run_claim(fake)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("is not on", err)
        self.assertEqual(fake.mutating(), [])
        fake = self.fake(heads=heads)
        code, _, err = run_claim(fake, slug="other", worktree=str(Path(self.tmp) / "x"))
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("rerun with the same --type/--slug", err)
        self.assertEqual(fake.mutating(), [])

    def test_reads_file_instead_of_origin(self):
        path = Path(self.tmp) / "ROADMAP.md"
        path.write_text(ROADMAP, encoding="utf-8")
        fake = self.fake()
        code, _, _ = run_claim(fake, file=str(path), dry_run=True)
        self.assertEqual(code, claim.EXIT_OK)
        self.assertFalse(any(c[:2] == ["git", "show"] for c, _ in fake.calls))


class CliTest(unittest.TestCase):
    def test_parser_rejects_unknown_type(self):
        with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
            roadmap.main(["claim", "--type", "nope", "REPO-002"])


if __name__ == "__main__":
    unittest.main()
