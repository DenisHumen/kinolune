# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/ci/flutter_impacted.py: python3 -m unittest tools/ci/test_flutter_impacted.py"""

from __future__ import annotations

import io
import os
import pathlib
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import flutter_impacted as fi  # noqa: E402

APP = "clients/flutter/app"


class SyntheticTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        w = self.write
        w(f"{APP}/pubspec.yaml", "name: app\n")
        w(f"{APP}/lib/main.dart", "import 'app.dart';\n")
        w(f"{APP}/lib/app.dart", "import 'screens/home_screen.dart';\nimport 'screens/other.dart';\n")
        w(f"{APP}/lib/widgets/poster.dart", "class Poster {}\n")
        w(f"{APP}/lib/screens/home_screen.dart", "import 'package:app/widgets/poster.dart';\n")
        w(f"{APP}/lib/screens/other.dart", "import 'package:pa_x/pa_x.dart';\n")
        w(f"{APP}/lib/util.dart", "library;\n\npart 'util_part.dart';\n")
        w(f"{APP}/lib/util_part.dart", "part of 'util.dart';\n")
        w(f"{APP}/lib/l10n/app_en.arb", "{}\n")
        w(f"{APP}/linux/runner/main.cc", "int main() {}\n")
        w(f"{APP}/test/support/test_app.dart", "import 'package:app/app.dart';\n")
        w(f"{APP}/test/support/fake.dart", "class Fake {}\n")
        w(f"{APP}/test/home_screen_test.dart",
          "import 'package:app/screens/home_screen.dart';\nimport 'support/test_app.dart';\n")
        w(f"{APP}/test/poster_card_test.dart", "void main() {}\n")
        w(f"{APP}/test/other_test.dart", "import 'support/test_app.dart';\nimport 'support/fake.dart';\n")
        w(f"{APP}/test/fake_user_test.dart", "import 'support/fake.dart';\n")
        w(f"{APP}/test/util_test.dart", "import 'package:app/util.dart';\n")
        w(f"{APP}/test/golden_test.dart", "final f = matchesGoldenFile('goldens/card_$name.png');\n")
        w(f"{APP}/test/goldens/card_dark.png", "png")
        w(f"{APP}/test/fixtures/unused.json", "{}")
        w(f"{APP}/test/lint_test.dart", "final d = Directory('lib');\n")
        w(f"{APP}/test/legal_test.dart", "final f = File('../../../docs/legal/privacy.md');\n")
        w(f"{APP}/test/embed_test.dart", "final f = File('linux/runner/webview.cc');\n")
        w("clients/flutter/packages/pa_x/pubspec.yaml", "name: pa_x\n")
        w("clients/flutter/packages/pa_x/lib/pa_x.dart",
          "export 'src/a.dart'\n    if (dart.library.io) 'src/b.dart';\n")
        w("clients/flutter/packages/pa_x/lib/src/a.dart", "")
        w("clients/flutter/packages/pa_x/lib/src/b.dart", "")
        w("clients/flutter/packages/pa_x/test/x_test.dart", "import 'package:pa_x/pa_x.dart';\n")
        w("design/flutter/pa_design/pubspec.yaml", "name: pa_design\n")
        w("design/flutter/pa_design/lib/pa_design.dart", "")
        self.ws = fi.Workspace(self.root)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(self, rel: str, text: str) -> None:
        p = self.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)

    def select(self, *changed: str) -> tuple[str, list[str], str]:
        try:
            return fi.select(self.ws, list(changed), APP)
        except fi.Full as e:
            return "full", [], str(e)

    def test_widget_selects_dependants_lint_and_named_tests(self) -> None:
        mode, files, _ = self.select(f"{APP}/lib/widgets/poster.dart")
        self.assertEqual(mode, "some")
        # home_screen_test imports the screen that uses the widget; other_test
        # reaches it only through the test_app.dart hub.
        self.assertEqual(files, ["test/home_screen_test.dart", "test/lint_test.dart", "test/poster_card_test.dart"])

    def test_part_files_and_conditional_exports(self) -> None:
        self.assertIn("test/util_test.dart", self.select(f"{APP}/lib/util_part.dart")[1])
        mode, files, _ = self.select("clients/flutter/packages/pa_x/lib/src/b.dart")
        self.assertEqual((mode, files), ("none", []))  # only other.dart -> app.dart (hub)
        self.write(f"{APP}/test/other_screen_test.dart", "import 'package:app/screens/other.dart';\n")
        self.ws = fi.Workspace(self.root)
        self.assertEqual(self.select("clients/flutter/packages/pa_x/lib/src/b.dart")[1], ["test/other_screen_test.dart"])

    def test_global_inputs_select_everything(self) -> None:
        for f in (
            "design/flutter/pa_design/lib/pa_design.dart",
            f"{APP}/lib/l10n/app_en.arb",
            f"{APP}/pubspec.yaml",
            "clients/flutter/packages/pa_x/pubspec.lock",
            f"{APP}/lib/main.dart",
            f"{APP}/lib/app.dart",
            f"{APP}/lib/widgets/tv_focus.dart",
            f"{APP}/lib/tv_mode/gamepad_input.dart",
            f"{APP}/test/support/test_app.dart",
            "clients/flutter/packages/pa_core/lib/src/rust/frb_generated.dart",
            "design/fonts/Inter.ttf",
            "tools/ci/flutter_impacted.py",
            f"{APP}/test/fixtures/unused.json",
        ):
            with self.subTest(changed=f):
                self.assertEqual(self.select(f)[0], "full")

    def test_arb_additions_select_l10n_tests_only(self) -> None:
        self.write(f"{APP}/test/l10n_test.dart", "void main() {}\n")
        self.write(f"{APP}/test/text_scale_ru_test.dart", "void main() {}\n")
        self.ws = fi.Workspace(self.root)
        arb = f"{APP}/lib/l10n/app_en.arb"
        self.write(arb, '{"a": "A", "@a": {}, "b": "B"}')
        base = {arb: '{"a": "A", "@a": {}}'}
        mode, files, _ = fi.select(self.ws, [arb], APP, base.get)
        self.assertEqual((mode, files), ("some", ["test/l10n_test.dart", "test/text_scale_ru_test.dart"]))
        for old in ('{"a": "Old"}', '{"a": "A", "@a": {"description": "x"}}', '{"a": "A", "gone": "G"}'):
            with self.subTest(base=old), self.assertRaises(fi.Full):
                fi.select(self.ws, [arb], APP, {arb: old}.get)
        with self.assertRaises(fi.Full):  # no base revision: be safe
            fi.select(self.ws, [arb], APP)
        with self.assertRaises(fi.Full):  # a new locale
            fi.select(self.ws, [arb], APP, {}.get)

    def test_changed_test_and_golden(self) -> None:
        self.assertEqual(self.select(f"{APP}/test/util_test.dart")[1], ["test/util_test.dart"])
        self.assertEqual(self.select(f"{APP}/test/goldens/card_dark.png")[1], ["test/golden_test.dart"])

    def test_helper_fan_in_threshold(self) -> None:
        self.assertEqual(self.select(f"{APP}/test/support/fake.dart")[1],
                         ["test/fake_user_test.dart", "test/other_test.dart"])
        with mock.patch.object(fi, "HELPER_FULL_FANIN", 2):
            self.assertEqual(self.select(f"{APP}/test/support/fake.dart")[0], "full")

    def test_files_outside_the_graph(self) -> None:
        self.assertEqual(self.select(f"{APP}/linux/runner/main.cc"), ("none", [], ""))
        self.assertEqual(self.select(f"{APP}/linux/runner/webview.cc")[1], ["test/embed_test.dart"])
        self.assertEqual(self.select("docs/legal/privacy.md")[1], ["test/legal_test.dart"])
        self.assertEqual(self.select("docs/ROADMAP.md", f"{APP}/README.md"), ("none", [], ""))

    def test_build_smoke_inputs(self) -> None:
        self.assertTrue(fi.run(self.root, [f"{APP}/linux/runner/main.cc"], APP)["build"])
        self.assertTrue(fi.run(self.root, [f"{APP}/pubspec.lock"], APP)["build"])
        self.assertFalse(fi.run(self.root, [f"{APP}/lib/widgets/poster.dart"], APP)["build"])

    def test_projects(self) -> None:
        res = fi.run(self.root, ["clients/flutter/packages/pa_x/lib/src/a.dart"], APP)
        self.assertEqual(res["projects"], [APP, "clients/flutter/packages/pa_x"])
        res = fi.run(self.root, [f"{APP}/lib/widgets/poster.dart"], APP)
        self.assertEqual(res["projects"], [APP])
        res = fi.run(self.root, ["design/flutter/pa_design/lib/pa_design.dart"], APP)
        self.assertEqual(len(res["projects"]), 3)

    def test_errors_fail_open(self) -> None:
        out = self.root / "gh_output"
        with mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(out)}), \
                redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            fi.main(["--root", str(self.root), "--files", str(self.root / "missing.txt")])
        text = out.read_text()
        self.assertIn("mode=full\n", text)
        self.assertIn("build=true\n", text)

    def test_github_output(self) -> None:
        changed = self.root / "changed.txt"
        changed.write_text(f"{APP}/lib/widgets/poster.dart\n")
        out = self.root / "gh_output"
        with mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(out)}), \
                redirect_stdout(io.StringIO()) as stdout, redirect_stderr(io.StringIO()):
            fi.main(["--root", str(self.root), "--files", str(changed)])
        self.assertIn("test/home_screen_test.dart", stdout.getvalue())
        text = out.read_text()
        self.assertIn("mode=some\ncount=3\n", text)
        self.assertIn("files<<EOF_FLUTTER_IMPACTED\ntest/home_screen_test.dart\n", text)


REPO = pathlib.Path(__file__).resolve().parents[2]


@unittest.skipUnless((REPO / APP / "pubspec.yaml").is_file(), "needs the repository checkout")
class RepoTest(unittest.TestCase):
    """Sanity checks on the real app (docs/dev/ci-affected.md)."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.ws = fi.Workspace(REPO)
        cls.tests = set(cls.ws.test_files(APP))

    def select(self, *changed: str) -> tuple[str, list[str]]:
        try:
            mode, files, _ = fi.select(self.ws, list(changed), APP)
        except fi.Full:
            return "full", []
        return mode, files

    def test_widely_used_widget_selects_its_dependants(self) -> None:
        widget = f"{APP}/lib/widgets/focusable.dart"
        direct = {t[len(APP) + 1 :] for t in self.ws.rev[widget] if t in self.tests}
        self.assertGreaterEqual(len(direct), 10)
        mode, files = self.select(widget)
        self.assertEqual(mode, "some")
        self.assertTrue(direct <= set(files), direct - set(files))
        self.assertLess(len(files), len(self.tests))

    def test_pa_design_and_strings_go_full(self) -> None:
        self.assertEqual(self.select("design/flutter/pa_design/lib/src/tokens.g.dart")[0], "full")
        self.assertEqual(self.select(f"{APP}/lib/l10n/app_ru.arb")[0], "full")
        self.assertEqual(self.select(f"{APP}/test/support/test_app.dart")[0], "full")

    def test_docs_only_selects_nothing(self) -> None:
        self.assertEqual(self.select("docs/ROADMAP.md"), ("none", []))

    def test_rust_core_change_selects_real_core_tests(self) -> None:
        mode, files = self.select("core/crates/pa-library/src/lib.rs")
        self.assertIn("test/library_queries_rust_test.dart", files)


if __name__ == "__main__":
    unittest.main()
