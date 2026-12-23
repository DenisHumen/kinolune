# SPDX-License-Identifier: MPL-2.0
"""Tests of homebrew_cask.py (PKG-008). Run: python3 -B -m unittest tools/release/test_homebrew_cask.py"""

from __future__ import annotations

import hashlib
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import homebrew_cask as cask  # noqa: E402

VERSION = "0.1.0-alpha.30"


class Cask(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.assets = pathlib.Path(tmp.name)
        self.digests = {}
        for arch in cask.ARCHS:
            name = f"kinolune-{VERSION}-macos-{arch}.dmg"
            (self.assets / name).write_text(arch)
            self.digests[name] = hashlib.sha256(arch.encode()).hexdigest()
        self.write_sums(self.digests)
        self.template = cask.TEMPLATE.read_text(encoding="utf-8")

    def write_sums(self, digests: dict[str, str]) -> None:
        text = "".join(f"{digest}  {name}\n" for name, digest in digests.items())
        (self.assets / "SHA256SUMS").write_text(text)

    def test_version_and_checksums(self) -> None:
        text = cask.render(VERSION, self.assets, self.template)
        self.assertIn(f'version "{VERSION}"', text)
        arm, intel = self.digests.values()
        self.assertIn(f'sha256 arm:   "{arm}",\n         intel: "{intel}"', text)
        self.assertNotIn("@", text)
        self.assertNotIn("emplate", text)
        self.assertTrue(text.startswith("# SPDX-" + "License-Identifier: MPL-2.0\ncask "))

    def test_file_that_is_not_the_released_one_fails(self) -> None:
        self.write_sums(dict.fromkeys(self.digests, "0" * 64))
        with self.assertRaisesRegex(ValueError, "SHA256SUMS"):
            cask.render(VERSION, self.assets, self.template)

    def test_bad_version_and_unknown_placeholder_fail(self) -> None:
        with self.assertRaises(ValueError):
            cask.render('1.0.0" evil', self.assets, self.template)
        with self.assertRaisesRegex(ValueError, "@OTHER@"):
            cask.render(VERSION, self.assets, self.template + "@OTHER@")


if __name__ == "__main__":
    unittest.main()
