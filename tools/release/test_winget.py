# SPDX-License-Identifier: MPL-2.0
"""Tests of winget.py, minisign.py and submit.sh (PKG-006). Run: python3 -B -m unittest tools/release/test_winget.py"""

from __future__ import annotations

import base64
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

import minisign  # noqa: E402
import winget  # noqa: E402

TEXTS = json.loads(winget.TEXTS.read_text(encoding="utf-8"))
SETUP = winget.SETUP.read_text(encoding="utf-8")
SUBMIT = winget.ROOT / "packaging/winget/submit.sh"


def release(version: str) -> dict:
    name = f"kinolune-{version}-windows-x64-setup.exe"
    tag = f"app-v{version}"
    return {
        "schema": 1, "product": "app", "version": version, "issued_at": "2027-01-02T03:04:05Z",
        "url": f"{winget.REPO}/releases/tag/{tag}",
        "assets": [{"name": name, "sha256": "ab" * 32, "flavor": "full",
                    "url": f"{winget.REPO}/releases/download/{tag}/{name}"}],
    }


class Manifests(unittest.TestCase):
    def test_a_stable_release(self) -> None:
        files = winget.manifests(release("1.2.3"), TEXTS, SETUP)
        self.assertEqual(sorted(files), [
            "Kinolune.Kinolune.installer.yaml", "Kinolune.Kinolune.locale.en-US.yaml",
            "Kinolune.Kinolune.locale.ru-RU.yaml", "Kinolune.Kinolune.locale.uk-UA.yaml", "Kinolune.Kinolune.yaml",
        ])
        installer = files["Kinolune.Kinolune.installer.yaml"]
        self.assertIn(f'InstallerSha256: {"AB" * 32}\n', installer)
        self.assertIn('ProductCode: "{C3AAEA23-CF87-4B39-BFFF-855E4693C7BE}_is1"\n', installer)
        self.assertIn('ReleaseDate: "2027-01-02"\n', installer)
        self.assertIn("\nMoniker: kinolune\n", files["Kinolune.Kinolune.locale.en-US.yaml"])
        for text in files.values():
            self.assertIn('\nPackageVersion: "1.2.3"\n', text)
            self.assertTrue(text.endswith(f'ManifestVersion: "{winget.SCHEMA}"\n'))
        self.assertEqual(str(winget.folder(release("1.2.3"))), "manifests/k/Kinolune/Kinolune/1.2.3")

    def test_a_pre_release_is_another_package(self) -> None:
        files = winget.manifests(release("1.2.3-beta.1"), TEXTS, SETUP)
        self.assertIn("Kinolune.Kinolune.Beta.yaml", files)
        self.assertFalse(any("Moniker" in text for text in files.values()))
        self.assertEqual(str(winget.folder(release("1.2.3-beta.1"))), "manifests/k/Kinolune/Kinolune/Beta/1.2.3-beta.1")

    def test_only_our_full_installer(self) -> None:
        for key, value in {"url": "https://example.org/setup.exe", "flavor": "store", "sha256": "0", "name": "x"}.items():
            bad = release("1.2.3")
            bad["assets"][0][key] = value
            with self.subTest(key), self.assertRaises(winget.ManifestError):
                winget.manifests(bad, TEXTS, SETUP)

    def test_texts_fit_the_limits_of_the_schema(self) -> None:
        self.assertEqual(list(TEXTS), ["en-US", "ru-RU", "uk-UA"])
        for name, text in TEXTS.items():
            with self.subTest(name):
                self.assertLessEqual(len(text["short"]), 256)
                self.assertLessEqual(len(text["description"]), 10000)
                self.assertLessEqual(len(text["tags"]), 16)
                self.assertTrue(all(len(tag) <= 40 for tag in text["tags"]))


class Signature(unittest.TestCase):
    """The remote config is signed with a real key: what rsign writes is what is read here."""

    def setUp(self) -> None:
        config = winget.ROOT / "config"
        self.key = (config / "minisign.pub").read_text(encoding="utf-8").splitlines()[1]
        self.data = (config / "remote-config.json").read_bytes()
        self.sig = (config / "remote-config.json.minisig").read_text(encoding="utf-8")

    def check(self, data=None, sig=None, name="remote-config.json", key=None) -> None:
        minisign.verify(key or self.key, data or self.data, sig or self.sig, name)

    def test_good(self) -> None:
        self.check()

    def test_bad(self) -> None:
        lines = self.sig.splitlines()
        flipped = bytearray(base64.b64decode(lines[1]))
        flipped[20] ^= 1
        other = bytearray(base64.b64decode(self.key))
        other[5] ^= 1
        for name, args in {
            "file": {"data": self.data + b" "},
            "signature": {"sig": "\n".join([lines[0], base64.b64encode(flipped).decode(), *lines[2:]])},
            "comment": {"sig": self.sig.replace("timestamp:", "timestamp:9")},
            "another file": {"name": "releases.json"},
            "another key": {"key": base64.b64encode(other).decode()},
            "cut": {"sig": lines[0]},
        }.items():
            with self.subTest(name), self.assertRaises(minisign.BadSignature):
                self.check(**args)


class Submit(unittest.TestCase):
    """Nothing leaves the machine until the switch is on."""

    def setUp(self) -> None:
        self.bash = shutil.which("bash")
        if self.bash is None or "System32" in self.bash or "WindowsApps" in self.bash:
            self.skipTest("no bash")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name)
        self.folder = self.tmp / "manifests"
        self.folder.mkdir()
        for name, text in winget.manifests(release("1.2.3"), TEXTS, SETUP).items():
            (self.folder / name).write_text(text, encoding="utf-8")
        self.calls = self.tmp / "calls"
        self.tool = self.tmp / "wingetcreate"
        self.tool.write_text(f'#!/bin/sh\necho "$@" >> "{self.calls.as_posix()}"\n', newline="\n")
        self.tool.chmod(0o755)

    def run_it(self, **env: str) -> subprocess.CompletedProcess:
        clean = {k: v for k, v in os.environ.items() if not k.startswith(("KINOLUNE_", "WINGET"))}
        return subprocess.run([self.bash, SUBMIT.as_posix(), self.folder.as_posix()], capture_output=True, text=True,
                              encoding="utf-8", env={**clean, "WINGETCREATE": self.tool.as_posix(), **env})

    def test_off_by_default(self) -> None:
        for value in ({}, {"KINOLUNE_WINGET_SUBMIT": "1"}):
            done = self.run_it(**value)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn("nothing was sent", done.stdout)
        self.assertFalse(self.calls.exists())

    def test_on(self) -> None:
        done = self.run_it(KINOLUNE_WINGET_SUBMIT="on")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("submit --prtitle", self.calls.read_text())
        self.assertIn("Kinolune.Kinolune version 1.2.3", self.calls.read_text())

    def test_half_a_manifest_is_refused(self) -> None:
        (self.folder / "Kinolune.Kinolune.installer.yaml").unlink()
        self.assertNotEqual(self.run_it(KINOLUNE_WINGET_SUBMIT="on").returncode, 0)
        self.assertFalse(self.calls.exists())


if __name__ == "__main__":
    unittest.main()
