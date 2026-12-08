# SPDX-License-Identifier: MPL-2.0
"""Tests for check_domain.py (SUB-034). Run: python3 -m unittest tools/ci/test_check_domain.py"""

from __future__ import annotations

import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import check_domain as lint  # noqa: E402

REPO = pathlib.Path(__file__).resolve().parents[2]


def check(files: dict[str, str | None]) -> list[str]:
    return lint.violations(files, files.get)


class DomainLint(unittest.TestCase):
    def test_mention_in_client_code_fails(self) -> None:
        found = check({"core/crates/pa-x/src/lib.rs": 'const A: &str = "https://api.kinolune.com";\n'})
        self.assertEqual(len(found), 1)
        self.assertTrue(found[0].startswith("core/crates/pa-x/src/lib.rs:1:"))

    def test_every_tree_and_case(self) -> None:
        files = {
            "clients/flutter/app/lib/a.dart": "x\n'https://Relay.Kinolune.COM'\n",
            "clients/apple/TV/A.swift": 'let u = "kinolune.com"\n',
            "server/src/b.rs": "// see docs.kinolune.com/x\n",
            "distro/admin/c.go": '"https://kinolune.com"\n',
        }
        found = check(files)
        self.assertEqual(len(found), 4)
        self.assertTrue(any(f.startswith("clients/flutter/app/lib/a.dart:2:") for f in found))

    def test_constants_modules_docs_and_other_trees_pass(self) -> None:
        files = {path: "https://api.kinolune.com\n" for path in lint.ALLOWED}
        files |= {
            "core/crates/pa-endpoints/README.md": "kinolune.com\n",
            "docs/adr/0226.md": "kinolune.com\n",
            "docs/site/src/pages/index.astro": "kinolune.com\n",
            "tools/ci/check_domain.py": "kinolune.com\n",
        }
        self.assertEqual(check(files), [])

    def test_look_alikes_and_binaries_pass(self) -> None:
        files = {
            "core/a.rs": "kinolune-content.com kinolune.community mykinolune.company\n",
            "clients/flutter/app/macos/Runner.xcodeproj/project.pbxproj": "kinolune.app\n",
            "core/b.png": None,
        }
        self.assertEqual(check(files), [])

    def test_repository_is_clean(self) -> None:
        found = lint.violations(lint.tracked(REPO), lint.reader(REPO))
        self.assertEqual(found, [], "\n".join(found))


if __name__ == "__main__":
    unittest.main()
