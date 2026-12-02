# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/legal/licence_audit.py (LEGAL-009).

Run: python3 -B -m unittest discover -s tools/legal -t tools/legal -v
"""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

import licence_audit as la

POLICY = la.load_policy()
ALLOWED = {"MIT", "Apache-2.0", "BSD-3-Clause", "Apache-2.0 WITH LLVM-exception"}


class SpdxTest(unittest.TestCase):
    def test_or_and_with(self) -> None:
        self.assertTrue(la.satisfiable("MIT OR GPL-3.0-only", ALLOWED))
        self.assertFalse(la.satisfiable("MIT AND GPL-3.0-only", ALLOWED))
        self.assertTrue(la.satisfiable("(MIT OR Apache-2.0) AND BSD-3-Clause", ALLOWED))
        self.assertTrue(la.satisfiable("Apache-2.0 WITH LLVM-exception OR GPL-2.0", ALLOWED))
        self.assertFalse(la.satisfiable("GPL-2.0-only WITH Classpath-exception-2.0", ALLOWED))

    def test_old_slash_style(self) -> None:
        self.assertEqual(la.normalize_expr("MIT/Apache-2.0"), "MIT OR Apache-2.0")
        self.assertTrue(la.satisfiable("MIT/Apache-2.0", ALLOWED))

    def test_broken_expression(self) -> None:
        with self.assertRaises(ValueError):
            la.satisfiable("(MIT OR Apache-2.0", ALLOWED)
        self.assertFalse(la.satisfiable("", ALLOWED))


class DetectTest(unittest.TestCase):
    def test_common_texts(self) -> None:
        self.assertEqual(la.detect_licence("Permission is hereby granted, free of charge, to any person"), "MIT")
        bsd3 = "Redistribution and use in source and binary forms ... Neither the name of Google"
        self.assertEqual(la.detect_licence(bsd3), "BSD-3-Clause")
        self.assertEqual(la.detect_licence("Redistribution and use in source and binary forms"), "BSD-2-Clause")
        self.assertEqual(la.detect_licence("something else"), "UNKNOWN")

    def test_mpl_mentions_gpl(self) -> None:
        text = "Mozilla Public License Version 2.0 ... the GNU General Public License, Version 2.0"
        self.assertEqual(la.detect_licence(text), "MPL-2.0")

    def test_lgpl_and_gpl(self) -> None:
        self.assertEqual(la.detect_licence("GNU LESSER GENERAL PUBLIC LICENSE Version 2.1"), "LGPL-2.1")
        self.assertEqual(la.detect_licence("GNU GENERAL PUBLIC LICENSE Version 3"), "GPL-3.0")


class NativeTest(unittest.TestCase):
    def native(self, lic: str) -> list[str]:
        return la.check_native([la.Native("x", "1", lic, "test", "test")], POLICY)

    def test_allowed(self) -> None:
        for lic in ("LGPL-2.1-or-later", "FTL", "BSD-2-Clause",
                    "GPL-3.0-or-later WITH GCC-exception-3.1",
                    "MIT AND GPL-3.0-or-later WITH Bison-exception-2.2"):
            self.assertEqual(self.native(lic), [], lic)

    def test_forbidden(self) -> None:
        for lic in ("GPL-2.0-or-later", "LGPL-3.0-or-later", "AGPL-3.0-only", "nonfree", "GPL-3.0-or-later"):
            self.assertNotEqual(self.native(lic), [], lic)

    def test_recipes_parse(self) -> None:
        names = {c.name for c in la.native_components(POLICY)}
        self.assertTrue({"ffmpeg", "mpv", "libsmb2", "media3"} <= names, names)


class PubTest(unittest.TestCase):
    def test_lockfile_and_policy(self) -> None:
        lock = (
            "packages:\n"
            "  good:\n    dependency: transitive\n    description:\n      name: good\n"
            '    source: hosted\n    version: "1.0.0"\n'
            "  copyleft:\n    dependency: \"direct main\"\n    description:\n      name: copyleft\n"
            '    source: hosted\n    version: "2.0.0"\n'
            "  unknown:\n    dependency: transitive\n    description:\n      name: unknown\n"
            '    source: hosted\n    version: "0.1.0"\n'
            "  flutter:\n    dependency: \"direct main\"\n    description: flutter\n"
            '    source: sdk\n    version: "0.0.0"\n'
        )
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "pubspec.lock"
            path.write_text(lock, encoding="utf-8")
            pkgs = la.pub_packages([path])
        self.assertEqual([p.name for p in pkgs], ["copyleft", "flutter", "good", "unknown"])
        errors = la.check_pub(pkgs, POLICY, {"good": "MIT", "copyleft": "LGPL-2.1"})
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(any("copyleft" in e and "not allowed" in e for e in errors))
        self.assertTrue(any("unknown" in e and "no licence" in e for e in errors))


class AssetsTest(unittest.TestCase):
    def test_forbidden_names_fonts_and_brands(self) -> None:
        files = [
            "docs/infuse-home.png",
            "design/fonts/SF-Pro.ttf",
            "clients/flutter/app/assets/brand/plex-logo.svg",
            "clients/flutter/app/test/goldens/twitch_home_phone.png",
            "clients/flutter/app/assets/brand/mark.svg",
            "core/crates/pa-probe/src/dolby.rs",
        ]
        errors = la.check_assets(files, POLICY)
        joined = "\n".join(errors)
        self.assertIn("infuse-home.png", joined)
        self.assertIn("SF-Pro.ttf", joined)
        self.assertIn("plex-logo.svg", joined)
        self.assertNotIn("twitch_home_phone.png", joined)  # golden screenshot, not a shipped asset
        self.assertNotIn("mark.svg", joined)
        self.assertNotIn("dolby.rs", joined)

    def test_swiftpm_remote(self) -> None:
        src = 'dependencies: [\n  .package(path: "../X"),\n  .package(url: "https://example.org/a.git", from: "1.0.0"),\n]'
        self.assertEqual(la._SWIFT_REMOTE.findall(src), ["https://example.org/a.git"])


class RustTest(unittest.TestCase):
    def test_grouping(self) -> None:
        def pkg(pid: str, name: str, lic: str | None) -> dict:
            return {"id": pid, "name": name, "version": "1.0.0", "license": lic, "license_file": None,
                    "repository": None, "manifest_path": f"/nonexistent/{name}/Cargo.toml"}

        def dep(pid: str, kind: str | None) -> dict:
            return {"pkg": pid, "dep_kinds": [{"kind": kind}]}

        meta = {
            "workspace_members": ["frb", "srv"],
            "packages": [pkg("frb", "pa-frb", "MPL-2.0"), pkg("srv", "pa-server", "MPL-2.0"),
                         pkg("a", "a", "MIT"), pkg("b", "b", "GPL-3.0-only"), pkg("c", "c", "MIT/Apache-2.0")],
            "resolve": {"nodes": [
                {"id": "frb", "deps": [dep("a", None), dep("c", "dev")]},
                {"id": "srv", "deps": [dep("a", None), dep("b", None)]},
                {"id": "a", "deps": []}, {"id": "b", "deps": []}, {"id": "c", "deps": []},
            ]},
        }
        crates = {c.name: c for c in la.rust_crates(meta)}
        self.assertEqual(crates["a"].group, "client")
        self.assertEqual(crates["b"].group, "server")
        self.assertEqual(crates["c"].group, "tools")
        self.assertEqual(crates["c"].license, "MIT OR Apache-2.0")
        errors = la.check_rust(list(crates.values()))
        self.assertEqual(len(errors), 1)
        self.assertIn("b 1.0.0", errors[0])


if __name__ == "__main__":
    unittest.main()
