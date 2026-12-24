# SPDX-License-Identifier: MPL-2.0
"""Tests of android_results.py (CI-006)."""

import tempfile
import unittest
from pathlib import Path

import android_results


class Check(unittest.TestCase):
    def run_check(self, *cases: str):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d) / "connected" / "debug"
            out.mkdir(parents=True)
            (out / "TEST-emulator.xml").write_text(
                f"<testsuite>{''.join(cases)}</testsuite>", encoding="utf-8"
            )
            return android_results.check(Path(d))

    @staticmethod
    def case(cls: str, inner: str = "") -> str:
        return f'<testcase classname="dev.projectalpha.player.{cls}" name="t">{inner}</testcase>'

    def test_passed(self):
        lines, problems = self.run_check(self.case("Media3PlaybackTest"))
        self.assertEqual((lines, problems), (["passed: 1"], []))

    def test_known_skip_is_named(self):
        lines, problems = self.run_check(
            self.case("Media3PlaybackTest"), self.case("SambaStreamingTest", "<skipped/>")
        )
        self.assertEqual(problems, [])
        self.assertIn("SambaStreamingTest.t", lines[0])

    def test_unknown_skip_fails(self):
        _, problems = self.run_check(
            self.case("Media3PlaybackTest"), self.case("AssSubtitlesTest", "<skipped/>")
        )
        self.assertEqual(problems, ["skipped without a reason: AssSubtitlesTest.t"])

    def test_failure(self):
        _, problems = self.run_check(
            self.case("Media3PlaybackTest"), self.case("X", "<failure>boom</failure>")
        )
        self.assertEqual(problems, ["failed: X.t"])

    def test_nothing_ran(self):
        with tempfile.TemporaryDirectory() as d:
            _, problems = android_results.check(Path(d))
        self.assertEqual(len(problems), 1)


if __name__ == "__main__":
    unittest.main()
