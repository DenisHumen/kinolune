# SPDX-License-Identifier: MPL-2.0
"""Tests of aur.py and the PKGBUILDs (PKG-004). Run: python3 -B -m unittest tools/release/test_aur.py"""

import pathlib
import re
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import aur  # noqa: E402

TEMPLATE = aur.TEMPLATE.read_text(encoding="utf-8")
GIT = (ROOT / "packaging/aur/kinolune-git/PKGBUILD").read_text(encoding="utf-8")
V = "0.1.0-alpha.30"
SUMS = f"{'a' * 64}  kinolune-{V}-linux-amd64.deb\n{'b' * 64} *kinolune-{V}-linux-arm64.deb\n"


class AurTest(unittest.TestCase):
    def test_render(self):
        text = aur.render(V, SUMS, TEMPLATE)
        self.assertIn("\npkgver=0.1.0alpha.30\n", text)
        self.assertIn(f"\n_version={V}\n", text)
        self.assertIn(f"sha256sums_x86_64=('{'a' * 64}')", text)
        self.assertIn(f"sha256sums_aarch64=('{'b' * 64}')", text)
        self.assertNotRegex(text, r"@[A-Z0-9_]+@")

    def test_stable_version(self):
        self.assertEqual(aur.pkgver("1.2.3"), "1.2.3")

    def test_bad_input(self):
        for version, sums in ((V, SUMS.splitlines()[0]), ("0.1.0", SUMS), ("v1", SUMS), (V, SUMS.replace("a" * 64, "abc"))):
            with self.subTest(version=version), self.assertRaises(ValueError):
                aur.render(version, sums, TEMPLATE)

    def test_unknown_placeholder(self):
        with self.assertRaises(ValueError):
            aur.render(V, SUMS, TEMPLATE + "@OTHER@")

    def test_flutter_of_the_git_package_is_the_one_of_releases(self):
        release = (ROOT / ".github/workflows/release-app.yml").read_text(encoding="utf-8")
        want = re.search(r'FLUTTER_VERSION: "([^"]+)"', release).group(1)
        self.assertEqual(
            re.search(r"^_flutter=(.+)$", GIT, re.M).group(1), want,
            "packaging/aur/kinolune-git/PKGBUILD: set _flutter and its sha256sums "
            "(flutter_infra_release/releases/releases_linux.json)")

    def test_both_packages_leave_updates_to_pacman(self):
        for text in (TEMPLATE, GIT):
            self.assertIn('echo pacman > "$pkgdir/opt/kinolune/package-type"', text)


if __name__ == "__main__":
    unittest.main()
