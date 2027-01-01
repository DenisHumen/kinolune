# SPDX-License-Identifier: MPL-2.0
"""Tests of msix.py (PKG-007). Run: python3 -B -m unittest tools/release/test_msix.py

On Windows with the Windows SDK a package of stand-in files is built and read
back; elsewhere that test is skipped.
"""

from __future__ import annotations

import os
import pathlib
import re
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import msix  # noqa: E402

TEMPLATE = (msix.SOURCE / "AppxManifest.xml.in").read_text(encoding="utf-8")
RULES = msix.RULES.read_text(encoding="utf-8")
VERSION = "0.1.0-alpha.34"
WHO = ("Kinolune.Test", "CN=00000000-0000-0000-0000-000000000000", "A & B")
ENV = dict(zip(msix.IDENTITY, WHO))


class Version(unittest.TestCase):
    def test_the_order_of_the_releases_is_kept(self) -> None:
        order = ["0.1.0-alpha.1", "0.1.0-alpha.34", "0.1.0-alpha.299", "0.1.0-beta.1", "0.1.0-rc.1", "0.1.0",
                 "0.1.1-alpha.1", "0.1.1", "0.1.64", "0.2.0-beta.1", "1.0.0", "1.0.1"]
        numbers = [tuple(int(n) for n in msix.store_version(v).split(".")) for v in order]
        self.assertEqual(numbers, sorted(set(numbers)))
        for major, minor, build, last in numbers:
            self.assertGreaterEqual(major, 1)
            self.assertLessEqual(max(major, minor, build), 65535)
            self.assertEqual(last, 0)
        self.assertEqual(msix.store_version(VERSION), "1.1.34.0")

    def test_what_has_no_place_in_the_order(self) -> None:
        for version in ("0.1", "0.1.0-dev.1", "0.1.0-alpha.300", "0.1.0-alpha.0", "0.1.65", "v1.0.0"):
            with self.subTest(version), self.assertRaises(msix.PackageError):
                msix.store_version(version)


class Identity(unittest.TestCase):
    def test_all_or_none(self) -> None:
        self.assertIsNone(msix.identity({}))
        self.assertEqual(msix.identity(ENV), WHO)
        for name in msix.IDENTITY:
            with self.subTest(name), self.assertRaisesRegex(msix.PackageError, name):
                msix.identity({**ENV, name: ""})

    def test_a_publisher_copied_wrong(self) -> None:
        with self.assertRaisesRegex(msix.PackageError, "CN="):
            msix.identity({**ENV, msix.IDENTITY[1]: "Kinolune"})


class Manifest(unittest.TestCase):
    def setUp(self) -> None:
        self.root = ET.fromstring(msix.manifest(TEMPLATE, VERSION, WHO, RULES))

    def test_identity(self) -> None:
        tag = self.root.find("f:Identity", msix.NS)
        self.assertEqual((tag.get("Name"), tag.get("Publisher"), tag.get("Version")), (*WHO[:2], "1.1.34.0"))
        self.assertEqual(self.root.findtext("f:Properties/f:PublisherDisplayName", None, msix.NS), WHO[2])

    def test_only_the_agreed_capabilities(self) -> None:
        self.assertEqual({c.get("Name") for c in self.root.find("f:Capabilities", msix.NS)}, msix.CAPABILITIES)

    def test_open_with_takes_what_the_library_takes(self) -> None:
        types = [e.text for e in self.root.iterfind(".//uap:FileType", msix.NS)]
        self.assertEqual(len(types), len(set(types)))
        self.assertTrue({".mkv", ".mp4", ".flac", ".m4b"} <= set(types))
        self.assertNotIn(".strm", types)
        # The music player of the app knows its files by a list of its own.
        links = (msix.ROOT / "clients/flutter/app/lib/platform/app_links.dart").read_text(encoding="utf-8")
        own = re.search(r"_audioExtensions = \{(.*?)\};", links, re.S).group(1)
        self.assertEqual(sorted(msix.extensions(RULES, "AUDIO_EXTENSIONS")), sorted(re.findall(r"'(\w+)'", own)))

    def test_the_words_exist_in_every_language(self) -> None:
        text = msix.manifest(TEMPLATE, VERSION, WHO, RULES)
        wanted = set(re.findall(r"ms-resource:(\w+)", text))
        languages = [r.get("Language") for r in self.root.find("f:Resources", msix.NS)]
        self.assertEqual(sorted(languages), sorted(p.name for p in (msix.SOURCE / "Strings").iterdir()))
        for language in languages:
            strings = ET.parse(msix.SOURCE / "Strings" / language / "Resources.resw")
            self.assertEqual({d.get("name") for d in strings.iterfind("data")}, wanted)

    def test_unknown_placeholder(self) -> None:
        with self.assertRaisesRegex(msix.PackageError, "@OTHER@"):
            msix.manifest(TEMPLATE + "@OTHER@", VERSION, WHO, RULES)


class Package(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name)

    def zip(self, **other: bytes) -> pathlib.Path:
        files = {name: b"stand-in" for name in (*msix.NEEDED, "README-windows.txt")}
        files |= {name.replace("__", "/").replace("_dll", ".dll"): data for name, data in other.items()}
        path = self.tmp / "app.zip"
        with zipfile.ZipFile(path, "w") as z:
            for name, data in files.items():
                z.writestr(f"kinolune-{VERSION}-windows-x64/{name}", data)
        return path

    def test_a_full_build_is_refused(self) -> None:
        with self.assertRaisesRegex(msix.PackageError, "full build"):
            msix.unpack(self.zip(pa_frb_dll=b"..kinolune-full-only:self-update.."), VERSION, self.tmp / "out")

    def test_a_zip_of_another_version_is_refused(self) -> None:
        with self.assertRaises(msix.PackageError):
            msix.unpack(self.zip(), "9.9.9", self.tmp / "out")

    def test_build(self) -> None:
        try:
            msix.sdk_bin(os.environ)
        except msix.PackageError:
            self.skipTest("no Windows SDK")
        env = {k: v for k, v in os.environ.items() if k not in msix.IDENTITY}
        package = msix.build(self.zip(), VERSION, self.tmp / "out", {**env, **ENV}, need_identity=True)
        self.assertEqual(package.name, f"kinolune-{VERSION}-windows-x64-store.msix")
        with zipfile.ZipFile(package) as z:
            self.assertNotIn("README-windows.txt", z.namelist())
            self.assertIn("Assets/Square44x44Logo.targetsize-32_altform-lightunplated.png", z.namelist())
        with self.assertRaisesRegex(msix.PackageError, "no identity"):
            msix.build(self.zip(), VERSION, self.tmp / "out", env, need_identity=True)
        self.assertIn("NOT-FOR-STORE", msix.build(self.zip(), VERSION, self.tmp / "out", env).name)


if __name__ == "__main__":
    unittest.main()
