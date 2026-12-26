# SPDX-License-Identifier: MPL-2.0
"""Unit tests for roadmap.py: python3 -m unittest discover -s tools/roadmap"""

import contextlib
import io
import json
import tempfile
import textwrap
import unittest
from pathlib import Path

import roadmap


def doc(body: str) -> str:
    return textwrap.dedent(body).lstrip("\n")


def task(id_, deps="—", mark=" ", title="Title", milestone=0, extra=""):
    return (
        f"- [{mark}] **{id_}** {title}{extra}\n"
        f"  - Что: something.\n"
        f"  - deps: {deps} · size: S · parallel: yes · веха: M{milestone} · ref: —\n"
        f"  - done when: tests pass.\n"
    )


def section(ws, *tasks):
    return f"### 3.1. {ws} — test\n\n" + "".join(tasks) + "\n"


class ParseTest(unittest.TestCase):
    def test_parses_fields(self):
        tasks = roadmap.parse(
            section("CORE", task("CORE-001"), task("CORE-002", "CORE-001", mark="x", milestone=1))
        )
        self.assertEqual([t.id for t in tasks], ["CORE-001", "CORE-002"])
        t = tasks[1]
        self.assertTrue(t.done)
        self.assertEqual(t.deps, ["CORE-001"])
        self.assertEqual((t.size, t.parallel, t.milestone), ("S", "yes", 1))
        self.assertEqual(t.workstream, "CORE")

    def test_multi_part_workstream(self):
        (t,) = roadmap.parse(section("PLAY-AND", task("PLAY-AND-007")))
        self.assertEqual(t.workstream, "PLAY-AND")

    def test_code_blocks_are_ignored(self):
        text = "```\n" + task("CORE-0NN".replace("NN", "01"), "BOGUS-999") + "```\n"
        self.assertEqual(roadmap.parse(text), [])

    def test_owner_cancelled_and_blocked(self):
        text = section(
            "REPO",
            task("REPO-001", extra=" (owner)"),
            "- [ ] ~~**REPO-002** Old thing~~ (отменена: не нужно)\n",
            task("REPO-003", title="New (blocked: DEC-001, DEC-002)"),
        )
        a, b, c = roadmap.parse(text)
        self.assertTrue(a.owner)
        self.assertTrue(b.cancelled)
        self.assertEqual(b.title, "Old thing")
        self.assertEqual(c.blocked_by, ["DEC-001", "DEC-002"])


def with_state(id_, line, **kw):
    return task(id_, **kw) + f"  - Состояние: {line}\n"


class StateTest(unittest.TestCase):
    """REPO-022: the optional «Состояние» line of an open task."""

    WRITTEN = "код есть, не проверено · 2026-12-26 · проверить на Windows · и на Android"

    def lint(self, *tasks):
        found, report = roadmap.lint(section("CORE", *tasks))
        return found, report.errors

    def test_parses(self):
        (a, b), errs = self.lint(with_state("CORE-001", self.WRITTEN), task("CORE-002"))
        self.assertEqual(errs, [])
        self.assertTrue(a.written)
        self.assertEqual(a.state_date, "2026-12-26")
        self.assertEqual(a.left, "проверить на Windows · и на Android")
        self.assertEqual(a.state_text, self.WRITTEN)
        self.assertEqual((b.state, b.written, b.state_text), (None, False, ""))

    def test_every_value(self):
        for value in roadmap.STATES:
            (t,), errs = self.lint(with_state("CORE-001", f"{value} · 2026-12-26 · всё"))
            self.assertEqual((errs, t.state), ([], value))

    def test_errors(self):
        for line, want in (
            ("готово · 2026-12-26 · ничего", "unknown state 'готово'"),
            ("кода нет · 2026-02-30 · всё", "no such date 2026-02-30"),
            ("кода нет · 26.12.2026 · всё", "state line must be"),
            ("кода нет · 2026-12-26", "state line must be"),
            ("кода нет", "state line must be"),
        ):
            (t,), errs = self.lint(with_state("CORE-001", line))
            self.assertEqual(len(errs), 1, errs)
            self.assertIn(want, errs[0])
            self.assertIsNone(t.state)

    def test_misspelled_key_and_second_line(self):
        for line in ("  - состояние: кода нет · 2026-12-26 · всё\n",
                     "  - **Состояние**: кода нет · 2026-12-26 · всё\n"):
            self.assertIn("state line must be", self.lint(task("CORE-001") + line)[1][0])
        twice = with_state("CORE-001", self.WRITTEN) + f"  - Состояние: {self.WRITTEN}\n"
        self.assertIn("more than one", self.lint(twice)[1][0])

    def test_done_task_ignores_it(self):
        for line in (self.WRITTEN, "как попало"):
            (t,), errs = self.lint(with_state("CORE-001", line, mark="x"))
            self.assertEqual((errs, t.state), ([], None))


class LintTest(unittest.TestCase):
    def errors(self, text):
        return roadmap.lint(text)[1].errors

    def test_clean_file(self):
        text = section("CORE", task("CORE-001"), task("CORE-002", "CORE-001"))
        self.assertEqual(self.errors(text), [])

    def test_duplicate_id(self):
        errs = self.errors(section("CORE", task("CORE-001"), task("CORE-001")))
        self.assertTrue(any("duplicate ID CORE-001" in e for e in errs), errs)

    def test_unknown_dependency(self):
        errs = self.errors(section("CORE", task("CORE-001", "CORE-404")))
        self.assertTrue(any("unknown dependency CORE-404" in e for e in errs), errs)

    def test_cycle(self):
        text = section(
            "CORE",
            task("CORE-001", "CORE-003"),
            task("CORE-002", "CORE-001"),
            task("CORE-003", "CORE-002"),
        )
        errs = self.errors(text)
        self.assertTrue(any("dependency cycle" in e for e in errs), errs)

    def test_self_dependency(self):
        errs = self.errors(section("CORE", task("CORE-001", "CORE-001")))
        self.assertTrue(any("depends on itself" in e for e in errs), errs)

    def test_ticked_with_open_dependency(self):
        text = section("CORE", task("CORE-001"), task("CORE-002", "CORE-001", mark="x"))
        errs = self.errors(text)
        self.assertTrue(any("ticked but dependency CORE-001" in e for e in errs), errs)

    def test_owner_ticked_early_is_warning(self):
        text = section(
            "DEC", task("DEC-001"), task("DEC-002", "DEC-001", mark="x", extra=" (owner)")
        )
        tasks, report = roadmap.lint(text)
        self.assertEqual(report.errors, [])
        self.assertTrue(any("decision taken early" in w for w in report.warnings))

    def test_milestone_ordering(self):
        text = section("CORE", task("CORE-001", milestone=2), task("CORE-002", "CORE-001"))
        errs = self.errors(text)
        self.assertTrue(any("later milestone M2" in e for e in errs), errs)

    def test_bad_deps_format(self):
        text = section("CORE", "- [ ] **CORE-001** T\n  - Что: x.\n  - deps: — · size: XL\n"
                       "  - done when: y.\n")
        errs = self.errors(text)
        self.assertTrue(any("deps line must be" in e for e in errs), errs)

    def test_missing_fields(self):
        errs = self.errors(section("CORE", "- [ ] **CORE-001** T\n"))
        self.assertEqual(len([e for e in errs if "missing" in e]), 3, errs)

    def test_wrong_section(self):
        errs = self.errors(section("NET", task("CORE-001")))
        self.assertTrue(any("listed under workstream NET" in e for e in errs), errs)

    def test_malformed_task_line(self):
        errs = self.errors(section("CORE", "- [ ] **core-1** lowercase\n"))
        self.assertTrue(any("malformed task line" in e for e in errs), errs)

    def test_title_marks(self):
        ok = section("SUB", task("SUB-001", title="[cloud] Relay"), task("SUB-002", title="[full] X"))
        self.assertEqual(self.errors(ok), [])
        tasks = roadmap.parse(ok)
        self.assertTrue(tasks[0].cloud)
        self.assertFalse(tasks[1].cloud)
        self.assertEqual(tasks[1].tags, {"full"})
        errs = self.errors(section("SUB", task("SUB-001", title="[clod] Relay")))
        self.assertTrue(any("unknown title mark [clod]" in e for e in errs), errs)
        errs = self.errors(section("SUB", task("SUB-001", title="[full] [store] X")))
        self.assertTrue(any("exclude each other" in e for e in errs), errs)
        # Priorities and other uppercase marks are not title tags.
        self.assertEqual(self.errors(section("BUG", task("BUG-001", title="[P1] Crash"))), [])

    def test_repeated_field_is_warning(self):
        t = task("CORE-001")
        deps_line = t.splitlines()[2] + "\n"
        text = section("CORE", t.replace(deps_line, deps_line * 2))
        tasks, report = roadmap.lint(text)
        self.assertEqual(report.errors, [])
        self.assertTrue(any("repeated" in w for w in report.warnings))

    def test_summary_mismatch_warns(self):
        text = section("CORE", task("CORE-001")) + "## 8. Сводка по количеству задач\n\n" \
            "| Workstream | Задач |\n|---|---|\n| CORE | 2 |\n"
        report = roadmap.lint(text)[1]
        self.assertTrue(any("CORE has 2 tasks, found 1" in w for w in report.warnings))


class NextTest(unittest.TestCase):
    TEXT = section(
        "CORE",
        task("CORE-001", mark="x"),
        task("CORE-002", "CORE-001"),
        task("CORE-003", "CORE-002"),
        task("CORE-004", "CORE-001", extra=" (owner)"),
        task("CORE-005", title="Wait (blocked: CORE-003)"),
    ) + section("NET", task("NET-001", "CORE-001"))

    def ids(self, **kw):
        return [t.id for t in roadmap.ready_tasks(roadmap.parse(self.TEXT), **kw)]

    def test_ready(self):
        self.assertEqual(self.ids(), ["CORE-002", "NET-001"])

    def test_workstream_filter(self):
        self.assertEqual(self.ids(workstreams=["net"]), ["NET-001"])

    def test_taken_by_open_pr(self):
        self.assertEqual(self.ids(taken={"CORE-002"}), ["NET-001"])


class NextCommandTest(unittest.TestCase):
    TEXT = section(
        "CORE",
        task("CORE-001"),
        with_state("CORE-002", "код есть, не проверено · 2026-12-26 · Windows"),
        with_state("CORE-003", "ждёт владельца · 2026-12-26 · ключ"),
        with_state("CORE-004", "ждёт другого · 2026-12-26 · CORE-001"),
        with_state("CORE-005", "часть кода · 2026-12-26 · экран"),
    )

    def run_next(self, *args):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "plan.md"
            path.write_text(self.TEXT, encoding="utf-8")
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = roadmap.main(["next", "--offline", "--file", str(path), *args])
        self.assertEqual(code, 0, err.getvalue())
        return out.getvalue(), err.getvalue()

    def test_tests_first_then_code_and_nothing_that_waits(self):
        out, err = self.run_next()
        test, write = out.split("Писать код")
        self.assertIn("Только проверить (код уже есть): 1", test)
        self.assertIn("CORE-002", test)
        self.assertIn("2026-12-26 · Windows", test)
        self.assertIn("CORE-001", write)
        self.assertIn("часть кода · 2026-12-26 · экран", write)
        self.assertNotIn("CORE-003", out)
        self.assertNotIn("CORE-004", out)
        self.assertIn("3 ready tasks (1 to test, 2 to write); 2 wait", err)

    def test_json_has_the_state(self):
        rows = json.loads(self.run_next("--json")[0])
        self.assertEqual([r["id"] for r in rows], ["CORE-002", "CORE-001", "CORE-005"])
        self.assertEqual((rows[0]["state"], rows[0]["left"]), (roadmap.WRITTEN, "Windows"))
        self.assertIsNone(rows[1]["state"])


class RealRoadmapTest(unittest.TestCase):
    def test_repository_roadmap_is_clean(self):
        path = roadmap.DEFAULT_FILE
        if not Path(path).exists():
            self.skipTest("docs/ROADMAP.md not found")
        tasks, report = roadmap.lint(roadmap.read_roadmap(Path(path)))
        self.assertEqual(report.errors, [])
        self.assertGreater(len(tasks), 100)



class ProgressTest(unittest.TestCase):
    def test_catalog_cells_and_platforms(self) -> None:
        text = textwrap.dedent(
            """\
            | ID | Проверка | Android | Windows | tvOS |
            |---|---|---|---|---|
            | T-1 | Играет видео | ✅ | 🤖 | — |
            | T-2 | Пауза | ⬜ | ❌ 2026-11-18 | ✅ |

            | Not | a catalog |
            |---|---|
            | x | ✅ |
            """
        )
        v, a, n, per = roadmap.catalog_counts(text)
        self.assertEqual((v, a, n), (2, 1, 5))
        self.assertEqual(per["Android"], (1, 2))
        self.assertEqual(per["tvOS"], (1, 1))

    def test_side_milestones_are_not_in_the_main_bar(self) -> None:
        self.assertIn(13, roadmap.SUBSCRIPTION_MILESTONES)
        self.assertTrue(
            roadmap.SUBSCRIPTION_MILESTONES.isdisjoint(roadmap.EXPERIMENTAL_MILESTONES)
        )
        self.assertIn(15, roadmap.SOCIAL_MILESTONES)
        self.assertTrue(roadmap.SOCIAL_MILESTONES <= roadmap.SIDE_MILESTONES)
        self.assertTrue(roadmap.SOCIAL_MILESTONES.isdisjoint(roadmap.SUBSCRIPTION_MILESTONES))
        self.assertIn(16, roadmap.ECOSYSTEM_MILESTONES)
        self.assertTrue(roadmap.ECOSYSTEM_MILESTONES <= roadmap.SIDE_MILESTONES)

    def test_detail_by_size_theme_and_side_milestones(self) -> None:
        text = section(
            "CORE",
            task("CORE-001", mark="x"),
            task("CORE-002", "CORE-001"),
            task("CORE-003", milestone=13),
        ) + section("TWI", task("TWI-001", milestone=11))
        tasks = roadmap.parse(text)
        lines = roadmap.progress_lines(tasks)
        self.assertTrue(lines[0].startswith("Kinolune"))
        self.assertIn("25% (1/4)", lines[0])
        system = next(l for l in lines if "Система" in l)
        self.assertIn("50% (1/2)", system)
        small = next(l for l in lines if "Маленькие" in l)
        self.assertIn("(1/2)", small)
        self.assertIn("готовы к работе: 1", small)
        theme = next(l for l in lines if "Ядро и источники" in l)
        self.assertIn("S1/2", theme)
        self.assertFalse(any("Twitch" in l and "▓" in l for l in lines[1:-2]))
        self.assertIn("0% (0/1)", next(l for l in lines if "Эксперименты" in l))
        self.assertIn("0% (0/1)", next(l for l in lines if "Подписка" in l))
        self.assertIn("0% (0/0)", next(l for l in lines if "Социальное" in l))
        self.assertIn("0% (0/0)", next(l for l in lines if "Экосистема" in l))
        self.assertEqual(len(roadmap.progress_lines(tasks, detail=False)), 9)
        deep = roadmap.tree_lines(tasks, deep=True, catalog=(0, 0, 0, {}))
        self.assertTrue(any(l.strip(" │├└─").startswith("CORE") for l in deep))
        self.assertTrue(deep[-1].startswith("└─ Проверки"))

    def test_site_has_its_own_theme(self) -> None:
        site = [name for name, ws in roadmap.THEMES if "SITE" in ws]
        self.assertEqual(site, ["Сайт"])
        self.assertEqual(dict(roadmap.THEMES)["Сайт"], ("SITE",))
        text = section("SITE", task("SITE-001", mark="x"), task("SITE-002")) + section(
            "DOC", task("DOC-001")
        )
        lines = roadmap.tree_lines(roadmap.parse(text))
        self.assertIn("50% (1/2)", next(l for l in lines if l.strip(" │├└─").startswith("Сайт")))
        self.assertIn("0% (0/1)", next(l for l in lines if "Документы и право" in l))

    def test_cloud_bar_counts_every_milestone(self) -> None:
        text = section(
            "SUB",
            task("SUB-001", mark="x", title="[cloud] Accounts", milestone=13),
            task("SUB-002", title="[cloud] Relay", milestone=13),
            task("SUB-003", title="Seam, not cloud", milestone=10),
            task("SUB-004", mark="x", title="[cloud] Early cloud piece", milestone=10),
            "- [ ] ~~**SUB-005** [cloud] Dropped~~ — отменено.\n",
        ) + section(
            "ECO", task("ECO-001", title="[cloud] Outside home", milestone=16)
        ) + section("BUG", task("BUG-001", title="[P1] [cloud] Relay crash"))
        tasks = roadmap.parse(text)
        self.assertEqual([t.id for t in roadmap.cloud_tasks(tasks)], ["SUB-001", "SUB-002", "SUB-004", "ECO-001"])
        lines = roadmap.tree_lines(tasks, detail=False)
        cloud = next(l for l in lines if roadmap.CLOUD_LABEL in l)
        self.assertTrue(cloud.startswith("├─ "))
        self.assertIn("50% (2/4)", cloud)
        self.assertIn("M10 1, M13 2, M16 1", cloud)
        self.assertIn("S2/4", cloud)
        # Cross-cutting: the tasks still count in their own bars.
        self.assertIn("50% (1/2)", next(l for l in lines if "Подписка" in l))
        self.assertIn("50% (1/2)", next(l for l in lines if "Система" in l))
        self.assertIn("0% (0/1)", next(l for l in lines if "Экосистема" in l))
        empty = roadmap.tree_lines(roadmap.parse(section("CORE", task("CORE-001"))), detail=False)
        self.assertIn("0% (0/0)", next(l for l in empty if roadmap.CLOUD_LABEL in l))

    def test_real_roadmap_cloud_marks(self) -> None:
        tasks, _ = roadmap.lint(roadmap.read_roadmap(roadmap.DEFAULT_FILE))
        cloud = {t.id for t in roadmap.cloud_tasks(tasks)}
        for tid in ("SUB-010", "SUB-011", "SUB-012", "SUB-013", "SUB-014", "SUB-015", "SUB-024", "SUB-030"):
            self.assertIn(tid, cloud)
        # Seams in the open app are not cloud features.
        for tid in ("SUB-002", "SUB-003", "SUB-004", "SUB-005", "SUB-006", "SUB-007"):
            self.assertNotIn(tid, cloud)

    def test_weighted(self) -> None:
        tasks = roadmap.parse(section("CORE", task("CORE-001", mark="x"), task("CORE-002")))
        tasks[1].size = "L"
        self.assertEqual(roadmap.weighted(tasks), (1, 9))

    def test_every_workstream_has_a_theme(self) -> None:
        tasks, _ = roadmap.lint(roadmap.read_roadmap(roadmap.DEFAULT_FILE))
        side = roadmap.SIDE_MILESTONES
        themed = {w for _, ws in roadmap.THEMES for w in ws}
        main = {t.workstream for t in tasks if t.milestone not in side} - roadmap.BUG_WORKSTREAMS
        self.assertEqual(main - themed, set())

    def test_forecast(self) -> None:
        text = section(
            "CORE",
            task("CORE-001", mark="x"),
            task("CORE-002", mark="x"),
            task("CORE-003"),
            task("CORE-004"),
        )
        tasks = roadmap.parse(text)
        history = [("2026-11-10", {"CORE-001"}), ("2026-11-12", {"CORE-001", "CORE-002"})]
        # 1 S task in 2 days, 2 S tasks left -> 4 days.
        eta = roadmap.forecast(tasks, history)
        self.assertIn("≈ 4 дн.", eta)
        self.assertIn("16.11.2026", eta)
        self.assertIsNone(roadmap.forecast(tasks, history[:1]))
        stalled = [("2026-11-10", {"CORE-001"}), ("2026-11-12", {"CORE-001"})]
        self.assertIn("нет данных", roadmap.forecast(tasks, stalled))
        tree = roadmap.tree_lines(tasks, eta=eta)
        self.assertTrue(any("Прогноз" in l and "≈ 4 дн." in l for l in tree))

    def test_bugs_have_their_own_bar(self) -> None:
        text = section("CORE", task("CORE-001", mark="x")) + section(
            "BUG",
            task("BUG-001", title="[P0] Leak"),
            task("BUG-002", mark="x", title="[P2] Line"),
        )
        lines = roadmap.tree_lines(roadmap.parse(text))
        system = next(l for l in lines if "Система" in l)
        self.assertIn("(1/1)", system)
        bugs = next(l for l in lines if "Баги" in l)
        self.assertIn("50% (1/2)", bugs)
        self.assertIn("P0 1", bugs)
        self.assertTrue(any("BUG-001" in l and "Leak" in l for l in lines))
        self.assertFalse(any("BUG-002" in l for l in lines))

    def test_bar(self) -> None:
        self.assertEqual(roadmap.bar(1, 4, 4), "▓░░░ 25% (1/4)")
        self.assertEqual(roadmap.bar(0, 0, 2), "░░ 0% (0/0)")
        self.assertEqual(roadmap.bar(1, 4, 4, written=1),
                         "▓▚░░ 25% (1/4) + 25% написано, не проверено (1)")
        self.assertEqual(roadmap.bar(1, 4, 4, pending=1, written=2),
                         "▓▒▚▚ 25% (1/4) + 25% не слито (1) + 50% написано, не проверено (2)")
        self.assertEqual(roadmap.bar(3, 4, 2, pending=1, written=1)[:2], "▓▓")

    def test_written_tasks_in_the_main_bar_and_the_themes(self) -> None:
        state = "код есть, не проверено · 2026-12-26 · Windows"
        tasks = roadmap.parse(
            section("CORE", task("CORE-001", mark="x"), with_state("CORE-002", state))
            + section("TWI", task("TWI-001"), task("TWI-002"))
        )
        find = lambda label: next(l for l in roadmap.tree_lines(tasks) if label in l)  # noqa: E731
        self.assertIn("25% (1/4) + 25% написано, не проверено (1)", find("Система"))
        self.assertIn("50% (1/2) + 50% написано, не проверено (1)", find("Ядро и источники"))
        self.assertNotIn("написано", find("Twitch"))
        roadmap.PENDING.add("CORE-002")  # ticked in an open PR: counted once
        self.addCleanup(roadmap.PENDING.clear)
        self.assertNotIn("написано", find("Система"))
        self.assertIn("не слито (1)", find("Система"))


if __name__ == "__main__":
    unittest.main()
