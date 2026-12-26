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
                trailer=None, file=None, dry_run=False, new=None)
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


def pr(number, title="", branch="x/y", **kw):
    return {"number": number, "title": title, "headRefName": branch,
            "url": f"https://github.com/o/r/pull/{number}", **kw}


class DoubleClaimTest(unittest.TestCase):
    """REPO-021: SYNC-020 was built twice, BUG-223 was two tasks."""

    def doubles(self, number, prs):
        return [(i, p["number"]) for i, p in claim.double_claims(number, prs)]

    def test_the_later_pr_is_the_double(self):
        prs = [pr(9, "test(sync): chaos [SYNC-020]"), pr(5, "feat(sync): failures [SYNC-020]")]
        self.assertEqual(self.doubles(9, prs), [("SYNC-020", 5)])
        self.assertEqual(self.doubles(5, prs), [])

    def test_a_branch_holds_a_task_too(self):
        prs = [pr(5, "docs: x", "fix/BUG-223-order"), pr(9, "fix(lib): y [BUG-223]")]
        self.assertEqual(self.doubles(9, prs), [("BUG-223", 5)])
        prs = [pr(5, "fix(lib): y [BUG-223]"), pr(9, "docs: x", "fix/BUG-223-order")]
        self.assertEqual(self.doubles(9, prs), [("BUG-223", 5)])

    def test_two_prs_on_purpose(self):
        first = pr(5, "feat(ui): app [SUB-030]")
        for line in ("Вместе с #5", "text\n\nTogether with https://github.com/o/r/pull/5\n"):
            self.assertEqual(self.doubles(9, [first, pr(9, "feat(srv): s [SUB-030]", body=line)]), [])
        other = pr(9, "feat(srv): s [SUB-030]", body="Вместе с #55\nСм. #5")
        self.assertEqual(self.doubles(9, [first, other]), [("SUB-030", 5)])

    def test_an_abandoned_draft_holds_nothing(self):
        old = pr(5, "feat(ui): a [UI-001]", isDraft=True, updatedAt="2020-01-01T00:00:00Z")
        self.assertEqual(self.doubles(9, [old, pr(9, "feat(ui): b [UI-001]")]), [])

    def test_prs_without_a_task_and_unknown_numbers(self):
        prs = [pr(5, "chore(deps): a", "dependabot/cargo/a"), pr(9, "chore(deps): b", "queue/1-2")]
        self.assertEqual(self.doubles(9, prs), [])
        self.assertEqual(self.doubles(10, prs), [])

    def test_check_pr_exit_codes(self):
        prs = [pr(5, "feat(ui): a [UI-001]"), pr(9, "feat(ui): b [UI-001]")]
        out = io.StringIO()
        self.assertEqual(claim.check_pr(9, FakeRun(prs), out, io.StringIO()), 1)
        self.assertIn("UI-001 is held by the older PR #5", out.getvalue())
        self.assertEqual(claim.check_pr(5, FakeRun(prs), io.StringIO(), io.StringIO()), 0)
        broken = FakeRun(prs, fail=lambda c: c[:1] == ["gh"])
        self.assertEqual(claim.check_pr(5, broken, io.StringIO(), io.StringIO()), 1)


class TaskFilesTest(unittest.TestCase):
    """REPO-022: a PR updates the file of every task in its title."""

    def missing(self, title, *files, **kw):
        return claim.missing_task_files({"title": title, **kw}, list(files))

    def test_task_file_open_or_done_or_notes(self):
        title = "fix(lib): x [PLAY-AND-007]"
        for path in ("docs/tasks/PLAY-AND/PLAY-AND-007.md",
                     "docs/tasks/done/PLAY-AND/PLAY-AND-007.md",
                     "docs/roadmap/notes/PLAY-AND-007.md"):
            self.assertEqual(self.missing(title, "core/a.rs", path), [])
        for path in ("core/a.rs", "docs/tasks/PLAY-AND/PLAY-AND-008.md",
                     "docs/checks/mac/PLAY-AND-007.md", "x/docs/roadmap/notes/PLAY-AND-007.md"):
            self.assertEqual(self.missing(title, path), ["PLAY-AND-007"])

    def test_every_id_of_the_title(self):
        title = "fix: x [BUG-001] [BUG-002] [BUG-001]"
        self.assertEqual(self.missing(title), ["BUG-001", "BUG-002"])
        self.assertEqual(self.missing(title, "docs/tasks/BUG/BUG-002.md"), ["BUG-001"])

    def test_free_prs(self):
        self.assertEqual(self.missing("docs: no task"), [])
        self.assertEqual(self.missing("fix: x [BUG-001]", isDraft=True), [])
        self.assertEqual(self.missing("revert: x [BUG-001]"), [])
        self.assertEqual(self.missing('Revert "fix: x [BUG-001]"'), [])
        self.assertEqual(self.missing("chore(release): release app 1.0 [BUG-001]"), [])
        self.assertEqual(
            self.missing("build(deps): x [BUG-001]", author={"login": "app/dependabot"}), [])
        self.assertEqual(self.missing("fix: x [BUG-001]", author={"login": "me"}), ["BUG-001"])

    def check(self, title, files, fail=False):
        def run(cmd, input=None):
            if fail:
                raise claim.CommandError(cmd, 1, "boom")
            return files if cmd[1] == "api" else json.dumps({"title": title, "isDraft": False})
        out, err = io.StringIO(), io.StringIO()
        return claim.check_task_files(7, run=run, out=out, err=err), out.getvalue(), err.getvalue()

    def test_exit_codes_and_a_message_in_one_line(self):
        code, out, _ = self.check("fix: x [BUG-001]", "core/a.rs\n")
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertEqual(out.count("\n"), 1)
        self.assertIn("docs/tasks/BUG/BUG-001.md", out)
        code, _, _ = self.check("fix: x [BUG-001]", "core/a.rs\ndocs/tasks/done/BUG/BUG-001.md\n")
        self.assertEqual(code, claim.EXIT_OK)
        code, _, err = self.check("", "", fail=True)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("not checked", err)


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

    def test_prints_the_state(self):
        _, out, _ = run_claim(self.fake(), dry_run=True)
        self.assertIn("REPO-002 has no state: search the code", out)
        state = "код есть, не проверено · 2026-12-26 · проверить на Windows"
        path = Path(self.tmp) / "plan.md"
        path.write_text(section("REPO", task("REPO-002") + f"  - Состояние: {state}\n"),
                        encoding="utf-8")
        code, out, err = run_claim(self.fake(), dry_run=True, file=str(path))
        self.assertEqual(code, claim.EXIT_OK, err)
        self.assertIn(f"REPO-002 state: {state}", out)

    def test_refuses_on_roadmap_state(self):
        for id_ in ("REPO-001", "REPO-003", "REPO-004", "REPO-005"):
            fake = self.fake()
            code, _, err = run_claim(fake, id_=id_)
            self.assertEqual(code, claim.EXIT_REFUSED, id_)
            self.assertIn("claim refused", err)
            self.assertEqual(fake.mutating(), [], id_)

    def test_new_task_takes_a_number_nobody_has(self):
        # 001 is on main, 002 in the title of a PR, 004 only a branch.
        fake = self.fake(prs=[pr(5, "fix(lib): a [BUG-002]")],
                         heads="0123\trefs/heads/fix/BUG-004-x\n")
        code, out, err = run_claim(fake, id_="bug", new="[P2] Lost position", scope="lib")
        self.assertEqual(code, claim.EXIT_OK, err)
        self.assertIn("claimed BUG-005", out)
        self.assertIn("docs/tasks/BUG/BUG-005.md", out)
        create = fake.mutating()[-1]
        self.assertEqual(create[create.index("--title") + 1],
                         "fix(lib): lost position [BUG-005]")

    def test_new_wants_a_workstream(self):
        fake = self.fake()
        code, _, err = run_claim(fake, id_="BUG-007", new="x", scope="lib")
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("--new takes a workstream", err)
        self.assertEqual(fake.mutating(), [])

    def test_an_error_in_another_task_stops_nobody(self):
        text = ROADMAP + section("CI", task("CI-001"), task("CI-001"))
        path = Path(self.tmp) / "ROADMAP.md"
        path.write_text(text, encoding="utf-8")
        code, _, err = run_claim(self.fake(), file=str(path), dry_run=True)
        self.assertEqual(code, claim.EXIT_OK, err)
        code, _, err = run_claim(self.fake(), id_="CI-001", file=str(path), dry_run=True)
        self.assertEqual(code, claim.EXIT_REFUSED)
        self.assertIn("duplicate ID CI-001", err)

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
