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
nextest:pa-server:libraries libraries_are_managed_through_the_api #566 2026-12-02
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
        self.assertEqual(entries[0].tracking, "#566")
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
                self.assertEqual(q.main(["stale", "--strict", "--today", "2026-12-15"]), 0)
                self.assertEqual(q.main(["stale", "--strict", "--today", "2026-12-16"]), 1)
                # Without --strict (CI): warnings only, the workflow stays green.
                summary = pathlib.Path(tmp) / "summary.md"
                with mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary)}):
                    self.assertEqual(q.main(["stale", "--today", "2027-06-01"]), 0)
                self.assertIn("libraries_are_managed_through_the_api", summary.read_text())


# A fake `cargo nextest run`: writes a JUnit report like nextest's to $JUNIT
# with the tests named in FAILED (a comma list of <binary-id>/<test>) failing
# in their last attempt and FLAKY ones passing on a retry, exits with $RC.
FAKE_NEXTEST = r"""
import os, sys
failed = [x for x in os.environ.get("FAILED", "").split(",") if x]
flaky = [x for x in os.environ.get("FLAKY", "").split(",") if x]
cases = {}
for x in failed + flaky + ["pa-server::libraries/other_test", "pa-library/profiles::tests::ok"]:
    b, t = x.split("/", 1)
    cases.setdefault(b, []).append(t)
if os.environ.get("NO_REPORT") != "1":
    with open(os.environ["JUNIT"], "w") as out:
        out.write('<?xml version="1.0" encoding="UTF-8"?>\n<testsuites name="nextest-run">\n')
        for b, ts in cases.items():
            out.write(f'<testsuite name="{b}">\n')
            for t in ts:
                out.write(f'<testcase name="{t}" classname="{b}">')
                if f"{b}/{t}" in failed:
                    out.write('<failure type="test failure"/><rerunFailure type="test failure"/>')
                elif f"{b}/{t}" in flaky:
                    out.write('<flakyFailure type="test failure"/>')
                out.write("</testcase>\n")
            out.write("</testsuite>\n")
        out.write("</testsuites>\n")
sys.exit(int(os.environ.get("RC", "0")))
"""


class NextestRun(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self.tmp.name)
        (self.dir / "nextest.py").write_text(FAKE_NEXTEST)
        self.junit = self.dir / "junit.xml"
        entries, _ = q.parse(LIST)
        self.patch = mock.patch.object(q, "load", lambda: entries)
        self.patch.start()

    def tearDown(self) -> None:
        self.patch.stop()
        self.tmp.cleanup()

    def wrap(self, rc: int, failed: str = "", flaky: str = "", no_report: bool = False) -> int:
        env = {"JUNIT": str(self.junit), "RC": str(rc), "FAILED": failed, "FLAKY": flaky,
               "NO_REPORT": "1" if no_report else "0"}
        with mock.patch.dict(os.environ, env):
            return q.main(["nextest", "--junit", str(self.junit), "--", sys.executable, str(self.dir / "nextest.py")])

    def test_green(self) -> None:
        self.assertEqual(self.wrap(0, flaky="pa-server::libraries/libraries_are_managed_through_the_api"), 0)

    def test_quarantined_still_failing_is_not_blocking(self) -> None:
        self.assertEqual(self.wrap(100, failed="pa-server::libraries/libraries_are_managed_through_the_api"), 0)

    def test_lib_binary_id(self) -> None:
        self.assertEqual(self.wrap(100, failed="pa-library/profiles::tests::pin_hash_round_trip"), 0)

    def test_other_failure_blocks(self) -> None:
        self.assertEqual(self.wrap(100, failed="pa-server::libraries/libraries_are_managed_through_the_api,pa-server::libraries/other_test"), 100)

    def test_same_name_in_another_binary_blocks(self) -> None:
        self.assertEqual(self.wrap(100, failed="pa-server::sync_hub/libraries_are_managed_through_the_api"), 100)

    def test_build_error_keeps_code(self) -> None:
        self.assertEqual(self.wrap(101, failed="pa-server::libraries/libraries_are_managed_through_the_api"), 101)

    def test_missing_or_stale_report_blocks(self) -> None:
        self.junit.write_text('<testsuites><testsuite name="pa-server::libraries"><testcase name="libraries_are_managed_through_the_api"><failure/></testcase></testsuite></testsuites>')
        self.assertEqual(self.wrap(100, no_report=True), 100)  # the old report is removed first
        self.assertFalse(self.junit.exists())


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
