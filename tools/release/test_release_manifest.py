# SPDX-License-Identifier: MPL-2.0
"""Tests of release_manifest.py (SITE-004, PKG-001). Run:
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


def make_source(d: Path, client=1, server=1, minor=9, sync=2):
    """A fake source tree with the protocol constants (fixed, so the
    fixture does not change with every API bump)."""
    files = {
        rm.CLIENT_API: f"pub const API_MAJOR: u32 = {client};\n",
        rm.SERVER_API: f"pub const API_MAJOR: u32 = {server};\n\npub const API_MINOR: u32 = {minor};\n",
        rm.SYNC_PROTO: f"pub const PROTOCOL_VERSION: u16 = {sync};\n",
    }
    for rel, text in files.items():
        (d / rel).parent.mkdir(parents=True, exist_ok=True)
        (d / rel).write_text(text)
    return d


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
        self.dir = Path(self.tmp.name) / "assets"
        self.dir.mkdir()
        self.src = make_source(Path(self.tmp.name) / "src")

    def tearDown(self):
        self.tmp.cleanup()

    def run_main(self, version="0.1.0-alpha.24"):
        out = self.dir / "out" / "releases.json"
        code = rm.main([
            "--version", version, "--repo", "DenisHumen/kinolune",
            "--assets", str(self.dir), "--out", str(out),
            "--issued-at", "2026-12-03T12:00:00Z", "--root", str(self.src),
        ])
        return code, out

    def test_matches_the_shared_fixture(self):
        make_release(self.dir)
        code, out = self.run_main()
        self.assertEqual(code, 0)
        self.assertEqual(out.read_text(), FIXTURE.read_text())

    def test_stable_release(self):
        make_release(self.dir, {"kinolune-1.2.3-linux-x86_64.AppImage": b"a\n"})
        doc = rm.build("1.2.3", "DenisHumen/kinolune", self.dir, "2026-12-03T12:00:00Z")
        self.assertEqual(doc["channel"], "stable")
        self.assertFalse(doc["prerelease"])
        self.assertEqual(doc["tag"], "app-v1.2.3")

    def test_signature_files_are_not_assets(self):
        make_release(self.dir, extra_sums="")
        doc = rm.build("0.1.0-alpha.24", "DenisHumen/kinolune", self.dir, "t")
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

    def test_misnamed_asset_fails(self):
        for name in ("app-linux.AppImage", "kinolune-0.1.0-alpha.23-linux-x86_64.AppImage",
                     "kinolune-0.1.0-alpha.24-", "kinolune-0.1.0-alpha.24-bad name.exe"):
            with self.subTest(name=name):
                for f in self.dir.iterdir():
                    f.unlink()
                make_release(self.dir, {**ASSETS, name: b"x\n"})
                self.assertEqual(self.run_main()[0], 1)

    def test_builds_are_marked_and_documents_are_not(self):
        v = "0.1.0-alpha.24"
        builds = [f"kinolune-{v}-{n}" for n in (
            "x86_64.AppImage", "android-arm64-v8a.apk", "linux-amd64.deb", "linux-x86_64.rpm",
            "macos-arm64.dmg", "windows-x64-setup.exe")]
        documents = [f"kinolune-{v}-sbom.spdx.json", f"kinolune-{v}-third-party.tar"]
        make_release(self.dir, {n: n.encode() for n in builds + documents})
        for flavor in ("full", "store"):
            doc = rm.build(v, "DenisHumen/kinolune", self.dir, "t", flavor=flavor)
            got = {a["name"]: a.get("flavor") for a in doc["assets"]}
            self.assertEqual(got, {**dict.fromkeys(builds, flavor), **dict.fromkeys(documents)})

    def test_file_of_an_unknown_kind_fails(self):
        make_release(self.dir, {**ASSETS, "kinolune-0.1.0-alpha.24-linux.snap": b"x\n"})
        self.assertEqual(self.run_main()[0], 1)

    def test_unknown_flavor_fails(self):
        make_release(self.dir)
        with self.assertRaises(rm.ManifestError):
            rm.build("0.1.0-alpha.24", "DenisHumen/kinolune", self.dir, "t", flavor="both")

    def test_compat_block(self):
        c = rm.compat_from_source(make_source(Path(self.tmp.name) / "c", client=3, server=3, minor=0, sync=1))
        self.assertEqual(c["server_api"], {"major": 3, "minor": 0, "min_major": 2, "max_major": 4})
        self.assertEqual(c["sync_protocol"], {"version": 1, "min": 1})
        c = rm.compat_from_source(make_source(Path(self.tmp.name) / "d", client=1, server=1, sync=5))
        self.assertEqual(c["server_api"]["min_major"], 1)
        self.assertEqual(c["sync_protocol"]["min"], 4)

    def test_client_and_server_api_must_agree(self):
        make_source(self.src, client=1, server=2)
        make_release(self.dir)
        self.assertEqual(self.run_main()[0], 1)

    def test_missing_constant_fails(self):
        (self.src / rm.SYNC_PROTO).write_text("pub const OTHER: u16 = 2;\n")
        make_release(self.dir)
        self.assertEqual(self.run_main()[0], 1)

    def test_this_checkout_has_the_constants(self):
        c = rm.compat_from_source(ROOT)
        self.assertGreaterEqual(c["server_api"]["major"], 1)
        self.assertLessEqual(c["server_api"]["min_major"], c["server_api"]["major"])
        self.assertGreaterEqual(c["sync_protocol"]["version"], c["sync_protocol"]["min"])

    def test_output_is_valid_json(self):
        make_release(self.dir)
        _, out = self.run_main()
        doc = json.loads(out.read_text())
        self.assertEqual(doc["schema"], 1)
        self.assertEqual(len(doc["assets"]), 2)


if __name__ == "__main__":
    unittest.main()
