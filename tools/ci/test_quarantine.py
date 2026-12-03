# SPDX-License-Identifier: MPL-2.0
"""Tests for quarantine.py. Run: python3 -m unittest tools/ci/test_quarantine.py"""

from __future__ import annotations

import datetime as dt
import json
import os
import pathlib
import sys
import tempfile
import textwrap
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import quarantine as q  # noqa: E402

LIST = """\
# comment
nextest:pa-server:libraries libraries_are_managed_through_the_api #570 2026-12-02
nextest:pa-library:lib profiles::tests::pin_hash_round_trip BUG-038 2026-12-01
flutter:app test/flaky_test.dart BUG-1 2026-12-03
xcode:AlphaPlayerKit AlphaPlayerKitTests/MPVEngineContractTests/testPlayPause BUG-039 2026-12-01
"""

# A fake `flutter test`: fails the files named in FAIL (a comma list),
# writing a --file-reporter json report like Flutter does.
FAKE_FLUTTER = r"""
import json, os, sys
args = sys.argv[1:]
report = next(a.split(":", 1)[1] for a in args if a.startswith("json:"))
files = [a for a in args if a.endswith(".dart")] or ["test/a_test.dart", "test/flaky_test.dart"]
counter = os.environ["COUNTER"]
run = int(open(counter).read()) if os.path.exists(counter) else 0
open(counter, "w").write(str(run + 1))
fail = os.environ.get("FAIL%d" % run, "").split(",")
rc = 0
with open(report, "w") as out:
    for i, f in enumerate(files):
        out.write(json.dumps({"type": "suite", "suite": {"id": i, "path": os.path.abspath(f)}}) + "\n")
        out.write(json.dumps({"type": "testStart", "test": {"id": 100 + i, "suiteID": i, "name": "t"}}) + "\n")
        bad = f in fail
        rc |= bad
        out.write(json.dumps({"type": "testDone", "testID": 100 + i, "result": "failure" if bad else "success", "skipped": False, "hidden": False}) + "\n")
sys.exit(rc)
"""


class Parse(unittest.TestCase):
    def test_valid_list(self) -> None:
        entries, errors = q.parse(LIST)
        self.assertEqual(errors, [])
        self.assertEqual([e.kind for e in entries], ["nextest", "nextest", "flutter", "xcode"])
        self.assertEqual(entries[0].tracking, "#570")
        self.assertEqual(entries[0].added, dt.date(2026, 12, 2))

    def test_errors(self) -> None:
        _, errors = q.parse(
            "nextest:pa-server libraries x BUG-1 2026-12-02\n"  # 5 fields
            "rust:pa x BUG-1 2026-12-02\n"  # unknown suite
            "flutter:app test/a.dart someone 2026-12-02\n"  # bad tracking
            "flutter:app test/a.dart BUG-1 02.12.2026\n"  # bad date
            "flutter:app test/b.dart BUG-1 2026-12-02\n"
            "flutter:app test/b.dart BUG-2 2026-12-03\n"  # duplicate
        )
        self.assertEqual(len(errors), 5, errors)


class Nextest(unittest.TestCase):
    def test_block_and_splice(self) -> None:
        entries, _ = q.parse(LIST)
        block = q.nextest_block(entries)
        self.assertIn("filter = 'package(pa-server) & binary(libraries) & test(=libraries_are_managed_through_the_api)'", block)
        self.assertIn("filter = 'package(pa-library) & kind(lib) & test(=profiles::tests::pin_hash_round_trip)'", block)
        self.assertNotIn("flaky_test", block)
        toml = "[profile.default]\nslow-timeout = '60s'\n"
        once = q.splice(toml, block)
        self.assertEqual(q.splice(once, block), once)  # idempotent
        self.assertTrue(once.startswith(toml))
        shorter = q.nextest_block(entries[:1])
        self.assertNotIn("pin_hash", q.splice(once, shorter))

    def test_repo_is_in_sync(self) -> None:
        entries = q.load()
        toml = q.NEXTEST.read_text(encoding="utf-8")
        self.assertEqual(q.splice(toml, q.nextest_block(entries)), toml)


class Stale(unittest.TestCase):
    def test_age(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "q.txt"
            path.write_text(LIST, encoding="utf-8")
            with mock.patch.object(q, "LIST", path), mock.patch.object(q, "load", lambda p=path: q.parse(p.read_text())[0]):
                self.assertEqual(q.main(["stale", "--today", "2026-12-15"]), 0)
                self.assertEqual(q.main(["stale", "--today", "2026-12-16"]), 1)


class Flutter(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self.tmp.name)
        (self.dir / "test").mkdir()
        for f in ("a_test.dart", "flaky_test.dart"):
            (self.dir / "test" / f).write_text("")
        (self.dir / "flutter.py").write_text(FAKE_FLUTTER)
        self.cwd = os.getcwd()
        os.chdir(self.dir)
        entries, _ = q.parse(LIST)
        self.patch = mock.patch.object(q, "load", lambda: entries)
        self.patch.start()

    def tearDown(self) -> None:
        self.patch.stop()
        os.chdir(self.cwd)
        self.tmp.cleanup()

    def wrap(self, **fails: str) -> int:
        env = {"COUNTER": str(self.dir / "count"), **{k.upper(): v for k, v in fails.items()}}
        with mock.patch.dict(os.environ, env):
            return q.main([
                "flutter", "--suite", "flutter:app", "--report", "build/r.json", "--",
                sys.executable, str(self.dir / "flutter.py"), "test", "--concurrency=2",
                "--file-reporter", "json:build/r.json", "test",
            ])

    def runs(self) -> int:
        return int((self.dir / "count").read_text())

    def test_green(self) -> None:
        (self.dir / "build").mkdir()
        self.assertEqual(self.wrap(), 0)
        self.assertEqual(self.runs(), 1)

    def test_quarantined_flake_passes_on_retry(self) -> None:
        (self.dir / "build").mkdir()
        self.assertEqual(self.wrap(fail0="test/flaky_test.dart"), 0)
        self.assertEqual(self.runs(), 2)
        retry = (self.dir / "build/r.json.retry.json").read_text()
        self.assertIn("flaky_test.dart", retry)
        self.assertNotIn("a_test.dart", retry)  # only the failed file reruns

    def test_quarantined_still_failing_is_not_blocking(self) -> None:
        (self.dir / "build").mkdir()
        self.assertEqual(self.wrap(fail0="test/flaky_test.dart", fail1="test/flaky_test.dart"), 0)
        self.assertEqual(self.runs(), 2)

    def test_other_failure_blocks_without_retry(self) -> None:
        (self.dir / "build").mkdir()
        self.assertEqual(self.wrap(fail0="test/flaky_test.dart,test/a_test.dart"), 1)
        self.assertEqual(self.runs(), 1)

    def test_missing_report_blocks(self) -> None:
        # build/ does not exist: the fake cannot write its report and crashes.
        self.assertNotEqual(self.wrap(fail0="test/flaky_test.dart"), 0)
        self.assertEqual(self.runs(), 1)


class Xcode(unittest.TestCase):
    RESULTS = {
        "testNodes": [{
            "nodeType": "Test Plan", "name": "AlphaPlayerKit", "result": "Failed",
            "children": [{
                "nodeType": "Unit test bundle", "name": "AlphaPlayerKitTests", "result": "Failed",
                "children": [
                    {"nodeType": "Test Suite", "name": "MPVEngineContractTests", "result": "Failed", "children": [
                        {"nodeType": "Test Case", "name": "testPlayPause()", "nodeIdentifier": "MPVEngineContractTests/testPlayPause()", "result": "Failed",
                         "children": [{"nodeType": "Failure Message", "name": "XCTAssertEqual failed"}]},
                        {"nodeType": "Test Case", "name": "testSeek()", "nodeIdentifier": "MPVEngineContractTests/testSeek()", "result": "Passed"},
                    ]},
                ],
            }],
        }],
    }

    def test_failed_ids(self) -> None:
        self.assertEqual(q.xcode_failed_tests(self.RESULTS), {"AlphaPlayerKitTests/MPVEngineContractTests/testPlayPause"})


class Retry(unittest.TestCase):
    def test_retry_cmd(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            os.makedirs(os.path.join(tmp, "test"))
            cwd = os.getcwd()
            os.chdir(tmp)
            try:
                cmd = q.flutter_retry_cmd(
                    ["flutter", "test", "--concurrency=8", "--file-reporter", "json:build/r.json", "test", "test/x_test.dart"],
                    "build/r.json", "build/r.json.retry.json", ["test/y_test.dart"],
                )
            finally:
                os.chdir(cwd)
        self.assertEqual(cmd, ["flutter", "test", "--concurrency=8", "--file-reporter", "json:build/r.json.retry.json", "test/y_test.dart"])


if __name__ == "__main__":
    unittest.main()
