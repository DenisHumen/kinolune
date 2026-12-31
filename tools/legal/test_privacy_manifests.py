# SPDX-License-Identifier: MPL-2.0
"""Tests of tools/legal/privacy_manifests.py (PKG-013).

Run: python3 -B -m unittest discover -s tools/legal -t tools/legal -v
"""

from __future__ import annotations

import plistlib
import tempfile
import unittest
from pathlib import Path

import privacy_manifests as pm


def manifest(**apis: list[str]) -> bytes:
    return plistlib.dumps(
        {
            "NSPrivacyTracking": False,
            "NSPrivacyTrackingDomains": [],
            "NSPrivacyCollectedDataTypes": [],
            "NSPrivacyAccessedAPITypes": [
                {"NSPrivacyAccessedAPIType": pm.PREFIX + k, "NSPrivacyAccessedAPITypeReasons": v}
                for k, v in apis.items()
            ],
        }
    )


class RepositoryTest(unittest.TestCase):
    def test_manifests_agree_with_the_sources(self) -> None:
        self.assertEqual([w for t in pm.TARGETS for w in pm.check_target(t)], [])


class ManifestTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "src").mkdir()
        self.target = pm.Target("p.xcprivacy", ("src",))

    def check(self, code: str, data: bytes) -> list[str]:
        (self.root / "src/a.swift").write_text(code)
        (self.root / "p.xcprivacy").write_bytes(data)
        return pm.check_target(self.target, self.root)

    def test_used_and_declared(self) -> None:
        self.assertEqual(self.check("UserDefaults.standard", manifest(UserDefaults=["CA92.1"])), [])

    def test_used_but_not_declared(self) -> None:
        self.assertIn("not declared", self.check("let t = info.systemUptime", manifest())[0])

    def test_declared_but_not_used(self) -> None:
        self.assertIn("nothing uses it", self.check("// UserDefaults", manifest(UserDefaults=["CA92.1"]))[0])

    def test_wrong_reason_and_tracking(self) -> None:
        self.assertIn("no reason of", self.check("UserDefaults()", manifest(UserDefaults=["35F9.1"]))[0])
        data = plistlib.loads(manifest())
        data["NSPrivacyTracking"] = True
        self.assertIn("must be false", self.check("", plistlib.dumps(data))[0])

    def test_collected_data(self) -> None:
        kind = "NSPrivacyCollectedDataType"
        email = {
            kind: f"{kind}EmailAddress",
            f"{kind}Linked": True,
            f"{kind}Tracking": False,
            f"{kind}Purposes": [f"{kind}PurposeAppFunctionality"],
        }

        def wrong(*entries: dict) -> list[str]:
            return self.check("", plistlib.dumps(plistlib.loads(manifest()) | {f"{kind}s": list(entries)}))

        self.assertIn("declared but not collected", wrong(email)[0])
        self.target = pm.Target("p.xcprivacy", ("src",), collects={"EmailAddress": (True, {"AppFunctionality"})})
        self.assertEqual(wrong(email), [])
        self.assertIn("collected but not declared", wrong()[0])
        self.assertIn("differ", wrong(email | {f"{kind}Linked": False})[0])
        self.assertIn("tracking", wrong(email | {f"{kind}Tracking": True})[0])

    def test_missing(self) -> None:
        self.assertIn("missing", pm.check_target(pm.Target("none.xcprivacy"), self.root)[0])


class BinaryTest(unittest.TestCase):
    def test_symbols(self) -> None:
        out = "                 U _fstat$INODE64\n_mach_absolute_time\n_status\n_OBJC_CLASS_$_NSUserDefaults\n"
        self.assertEqual(pm.categories(out), {"FileTimestamp", "SystemBootTime", "UserDefaults"})

    def test_a_framework_is_covered_by_itself_or_by_the_app(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "A.app"
            fw = app / "Frameworks/L.framework"
            fw.mkdir(parents=True)
            (fw / "L").write_bytes(b"\xcf\xfa\xed\xfe")
            uses = lambda _: {"DiskSpace"}  # noqa: E731
            self.assertEqual([w.replace("\\", "/") for w in pm.check_bundle(app, uses)], ["Frameworks/L.framework/L: DiskSpace is not declared"])
            engine = app / "Frameworks/FlutterMacOS.framework"
            engine.mkdir()
            (engine / "FlutterMacOS").write_bytes(b"\xcf\xfa\xed\xfe")
            self.assertEqual(len(pm.check_bundle(app, uses)), 1)  # Flutter's own engine for macOS is left out
            (app / "PrivacyInfo.xcprivacy").write_bytes(manifest(DiskSpace=["E174.1"]))
            self.assertEqual(pm.check_bundle(app, uses), [])


if __name__ == "__main__":
    unittest.main()
