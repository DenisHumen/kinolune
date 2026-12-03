# SPDX-License-Identifier: MPL-2.0
"""Tests of release_manifest.py (SITE-004). Run:
python3 -m unittest tools/release/test_release_manifest.py

The generated document must equal core/crates/pa-update/testdata/releases.json,
which pa_update::manifest parses in its own tests: one contract for both sides.
"""

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))

import release_manifest as rm  # noqa: E402

FIXTURE = ROOT / "core/crates/pa-update/testdata/releases.json"
ASSETS = {
    "kinolune-0.1.0-alpha.24-linux-x86_64.AppImage": b"appimage\n",
    "kinolune-0.1.0-alpha.24-windows-x64-setup.exe": b"setup\n",
}


def make_release(d: Path, assets=ASSETS, extra_sums=""):
    lines = []
    for name, body in assets.items():
        (d / name).write_bytes(body)
        lines.append(f"{hashlib.sha256(body).hexdigest()}  {name}")
    (d / "SHA256SUMS").write_text("\n".join(lines) + "\n" + extra_sums)
    (d / "SHA256SUMS.minisig").write_text("sig")


class ReleaseManifestTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def run_main(self, version="0.1.0-alpha.24"):
        out = self.dir / "out" / "releases.json"
        code = rm.main([
            "--version", version, "--repo", "DenisHumen/kinolune",
            "--assets", str(self.dir), "--out", str(out),
            "--issued-at", "2026-12-03T12:00:00Z",
        ])
        return code, out

    def test_matches_the_shared_fixture(self):
        make_release(self.dir)
        code, out = self.run_main()
        self.assertEqual(code, 0)
        self.assertEqual(out.read_text(), FIXTURE.read_text())

    def test_stable_release(self):
        make_release(self.dir)
        doc = rm.build("1.2.3", "DenisHumen/kinolune", self.dir, "2026-12-03T12:00:00Z")
        self.assertEqual(doc["channel"], "stable")
        self.assertFalse(doc["prerelease"])
        self.assertEqual(doc["tag"], "app-v1.2.3")

    def test_signature_files_are_not_assets(self):
        make_release(self.dir, extra_sums="")
        doc = rm.build("1.2.3", "DenisHumen/kinolune", self.dir, "t")
        self.assertNotIn("SHA256SUMS.minisig", [a["name"] for a in doc["assets"]])

    def test_missing_asset_fails(self):
        make_release(self.dir)
        (self.dir / "kinolune-0.1.0-alpha.24-windows-x64-setup.exe").unlink()
        self.assertEqual(self.run_main()[0], 1)

    def test_changed_asset_fails(self):
        make_release(self.dir)
        (self.dir / "kinolune-0.1.0-alpha.24-windows-x64-setup.exe").write_bytes(b"evil")
        self.assertEqual(self.run_main()[0], 1)

    def test_bad_version_fails(self):
        make_release(self.dir)
        self.assertEqual(self.run_main("v1.2")[0], 1)

    def test_malformed_sums_fails(self):
        make_release(self.dir, extra_sums="nonsense\n")
        self.assertEqual(self.run_main()[0], 1)

    def test_path_in_name_fails(self):
        make_release(self.dir, extra_sums=f"{'a' * 64}  ../x\n")
        self.assertEqual(self.run_main()[0], 1)

    def test_output_is_valid_json(self):
        make_release(self.dir)
        _, out = self.run_main()
        doc = json.loads(out.read_text())
        self.assertEqual(doc["schema"], 1)
        self.assertEqual(len(doc["assets"]), 2)


if __name__ == "__main__":
    unittest.main()
