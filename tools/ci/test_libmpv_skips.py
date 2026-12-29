# SPDX-License-Identifier: MPL-2.0
"""Tests of libmpv_skips.py (BUG-408)."""

import json
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import libmpv_skips  # noqa: E402


def report(*tests: tuple[str, bool, bool]) -> str:
    """`(file, skipped, hidden)` as `flutter test` writes them."""
    lines = ["not json", "[]"]
    for i, (name, skipped, hidden) in enumerate(tests):
        lines += [
            json.dumps({"type": "suite", "suite": {"id": i, "path": f"/x/test/{name}"}}),
            json.dumps({"type": "testStart", "test": {"id": 100 + i, "suiteID": i, "name": "t"}}),
            json.dumps({"type": "testDone", "testID": 100 + i, "skipped": skipped, "hidden": hidden}),
        ]
    return "\n".join(lines)


class LibmpvSkips(unittest.TestCase):
    def check(self, files: list[str], *tests: tuple[str, bool, bool]) -> list[str]:
        return libmpv_skips.problems(libmpv_skips.count(report(*tests)), files)

    def test_all_ran(self) -> None:
        self.assertEqual(self.check(["a_libmpv_test.dart"], ("a_libmpv_test.dart", False, False)), [])

    def test_a_skip_is_a_failure(self) -> None:
        bad = self.check(
            ["a_libmpv_test.dart"], ("a_libmpv_test.dart", False, False), ("a_libmpv_test.dart", True, False)
        )
        self.assertEqual(bad, ["a_libmpv_test.dart: 1 skipped, 0 allowed"])

    def test_a_file_that_ran_nothing_is_a_failure(self) -> None:
        self.assertEqual(self.check(["a_libmpv_test.dart"]), ["a_libmpv_test.dart: no test ran"])
        # The hidden "loading" test is not a test.
        self.assertEqual(
            self.check(["a_libmpv_test.dart"], ("a_libmpv_test.dart", False, True)),
            ["a_libmpv_test.dart: no test ran"],
        )

    def test_known_skips(self) -> None:
        netem, gapless = "netem_libmpv_test.dart", "gapless_libmpv_test.dart"
        self.assertEqual(self.check([netem], (netem, True, False), (netem, True, False)), [])
        self.assertEqual(self.check([gapless], (gapless, True, False), (gapless, False, False)), [])
        self.assertEqual(
            self.check([gapless], (gapless, True, False), (gapless, True, False)),
            [f"{gapless}: 2 skipped, 1 allowed"],
        )

    def test_the_known_files_are_there(self) -> None:
        for name in libmpv_skips.ALLOWED:
            self.assertTrue((libmpv_skips.TESTS / name).is_file(), name)


if __name__ == "__main__":
    unittest.main()
