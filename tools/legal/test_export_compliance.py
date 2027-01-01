# SPDX-License-Identifier: MPL-2.0
"""The answer about encryption is in the builds for the App Store (PKG-013).

`true` is refused without the code of approved documents (BUG-481), a missing
key makes App Store Connect ask again for every build.
"""

from __future__ import annotations

import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
KEY = "ITSAppUsesNonExemptEncryption"


class ExportCompliance(unittest.TestCase):
    def test_iphone(self) -> None:
        plist = plistlib.loads((ROOT / "clients/flutter/app/ios/Runner/Info.plist").read_bytes())
        self.assertIs(plist.get(KEY), False)

    def test_apple_tv(self) -> None:
        project = (ROOT / "clients/apple/TVApp/project.yml").read_text(encoding="utf-8")
        self.assertEqual(re.findall(rf"^ +{KEY}: (\S+)$", project, re.M), ["false"])


if __name__ == "__main__":
    unittest.main()
