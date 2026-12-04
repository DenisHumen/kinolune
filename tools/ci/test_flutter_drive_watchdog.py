# SPDX-License-Identifier: MPL-2.0
"""Tests for flutter_drive_watchdog.py.

Run: python3 -m unittest tools/ci/test_flutter_drive_watchdog.py
"""

from __future__ import annotations

import io
import os
import pathlib
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import flutter_drive_watchdog as w  # noqa: E402

# A fake `flutter drive`: run number N (counted in COUNTER) follows the
# scenario in SCENARIO<N> (falls back to SCENARIO), one of:
#   pass     build, connect, pass
#   fail     build, connect, a test fails (exit 1)
#   hang     build, then sleep without connecting
#   nobuild  sleep before the build is done
#   flake    build, launch error, exit 1
#   buildfail  the Xcode build fails (exit 1)
#   slowtest   build, connect, then sleep
FAKE = r"""
import os, sys, time
counter = os.environ["COUNTER"]
run = int(open(counter).read()) if os.path.exists(counter) else 0
open(counter, "w").write(str(run + 1))
s = os.environ.get("SCENARIO%d" % run) or os.environ["SCENARIO"]
def say(line):
    print(line, flush=True)
say("Running Xcode build...")
if s == "nobuild":
    time.sleep(30)
if s == "buildfail":
    say("Error (Xcode): build failed"); sys.exit(1)
say("Xcode build done.                                            3.1s")
if s == "hang":
    time.sleep(30)
if s == "flake":
    say("Error waiting for a debug connection: The log reader stopped unexpectedly")
    sys.exit(1)
say("VMServiceFlutterDriver: Connecting to Flutter application at http://127.0.0.1:1/x=/")
if s == "slowtest":
    time.sleep(30)
if s == "fail":
    say("Some tests failed."); sys.exit(1)
say("All tests passed.")
"""


class WatchdogTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        d = pathlib.Path(self.tmp.name)
        self.fake = d / "fake_drive.py"
        self.fake.write_text(FAKE)
        self.counter = d / "counter"
        self.retries = d / "retries"
        self.env = dict(os.environ)
        self.addCleanup(self._restore_env)

    def _restore_env(self) -> None:
        os.environ.clear()
        os.environ.update(self.env)

    def run_wd(self, scenario: str, *extra: str, **per_run: str) -> tuple[int, str, int, float]:
        os.environ["COUNTER"] = str(self.counter)
        os.environ["SCENARIO"] = scenario
        for k, v in per_run.items():
            os.environ[k.upper()] = v
        out = io.StringIO()
        start = time.monotonic()
        rc = w.main(
            [
                "--connect-timeout", "0.6",
                "--build-timeout", "1.5",
                "--run-timeout", "0.8",
                "--grace", "1",
                "--poll", "0.05",
                "--on-retry", f"echo x >> {self.retries}",
                *extra,
                "--",
                sys.executable, "-I", str(self.fake),
            ],
            out=out,
        )
        took = time.monotonic() - start
        runs = int(self.counter.read_text()) if self.counter.exists() else 0
        return rc, out.getvalue(), runs, took

    def retries_run(self) -> int:
        return len(self.retries.read_text().splitlines()) if self.retries.exists() else 0

    def test_pass_first_try(self) -> None:
        rc, out, runs, _ = self.run_wd("pass")
        self.assertEqual((rc, runs), (0, 1))
        self.assertIn("All tests passed.", out)
        self.assertEqual(self.retries_run(), 0)

    def test_failing_test_fails_without_retry(self) -> None:
        rc, out, runs, _ = self.run_wd("fail")
        self.assertEqual((rc, runs), (1, 1))
        self.assertIn("::error::flutter drive failed with status 1", out)
        self.assertEqual(self.retries_run(), 0)

    def test_build_failure_is_not_retried(self) -> None:
        rc, _, runs, _ = self.run_wd("buildfail")
        self.assertEqual((rc, runs), (1, 1))

    def test_hang_is_killed_fast_and_retried(self) -> None:
        rc, out, runs, took = self.run_wd("hang", SCENARIO2="pass")
        self.assertEqual((rc, runs), (0, 3))
        self.assertEqual(out.count("::warning::flutter drive never connected"), 2)
        self.assertEqual(self.retries_run(), 2)
        self.assertLess(took, 15)  # the fake sleeps 30 s: it was killed

    def test_hang_every_try_fails(self) -> None:
        rc, out, runs, _ = self.run_wd("hang", "--tries", "2")
        self.assertEqual((rc, runs), (1, 2))
        self.assertIn("in 2 tries (BUG-039)", out)
        self.assertEqual(self.retries_run(), 1)

    def test_no_build_end_counts_as_hang(self) -> None:
        rc, _, runs, _ = self.run_wd("nobuild", SCENARIO1="pass")
        self.assertEqual((rc, runs), (0, 2))

    def test_launch_error_before_connection_is_retried(self) -> None:
        rc, out, runs, _ = self.run_wd("flake", SCENARIO1="pass")
        self.assertEqual((rc, runs), (0, 2))
        self.assertIn("could not launch the app (status 1)", out)

    def test_slow_test_after_connection_fails_without_retry(self) -> None:
        rc, out, runs, took = self.run_wd("slowtest")
        self.assertEqual((rc, runs), (124, 1))
        self.assertIn("after the driver connected", out)
        self.assertLess(took, 15)

    def test_macos_build_line_starts_the_connection_timer(self) -> None:
        state = w.Try()
        state.feed("✓ Built build/macos/Build/Products/Debug/example.app\n")
        self.assertIsNotNone(state.built_at)
        self.assertFalse(state.connected)


if __name__ == "__main__":
    unittest.main()
