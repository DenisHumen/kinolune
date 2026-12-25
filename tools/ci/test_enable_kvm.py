# SPDX-License-Identifier: MPL-2.0
"""Tests of enable-kvm.sh (CI-020): a slow udev, a dead udev, no device."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("enable-kvm.sh")

# `sudo` runs the command, but as the runner it may not change the device
# unless the test lets it; `udevadm trigger` opens the device $UDEV_DELAY
# seconds later in the background, as udev does.
SUDO = '#!/bin/sh\necho "sudo $*" >> "$CALLS"\nexec "$@"\n'
UDEVADM = """#!/bin/sh
if [ "$1" = trigger ] && [ -n "$UDEV_DELAY" ]; then
  (sleep "$UDEV_DELAY"; /bin/chmod 0666 "$KVM_DEVICE") >/dev/null 2>&1 &
fi
"""
CHMOD = '#!/bin/sh\n[ -n "$CHMOD_FAILS" ] || exec /bin/chmod "$@"\n'


@unittest.skipIf(os.name == "nt" or (hasattr(os, "geteuid") and os.geteuid() == 0), "needs file modes, not as root")
class EnableKvm(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.dir = Path(d.name)
        for name, text in {"sudo": SUDO, "udevadm": UDEVADM, "chmod": CHMOD}.items():
            path = self.dir / "bin" / name
            path.parent.mkdir(exist_ok=True)
            path.write_text(text)
            path.chmod(0o755)
        self.device = self.dir / "kvm"
        self.device.touch()
        self.device.chmod(0o400)

    def run_script(self, **env: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", str(SCRIPT)],
            capture_output=True,
            text=True,
            timeout=60,
            env={
                "PATH": f"{self.dir / 'bin'}:{os.environ['PATH']}",
                "CALLS": str(self.dir / "calls"),
                "KVM_DEVICE": str(self.device),
                "KVM_RULES": str(self.dir / "rules"),
                "KVM_WAIT": "3",
                **env,
            },
        )

    def calls(self) -> str:
        path = self.dir / "calls"
        return path.read_text() if path.exists() else ""

    def test_waits_for_a_slow_udev(self):
        r = self.run_script(UDEV_DELAY="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("chmod", self.calls())
        self.assertIn('MODE="0666"', (self.dir / "rules").read_text())

    def test_chmod_when_udev_does_nothing(self):
        r = self.run_script(KVM_WAIT="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("sudo chmod 0666", self.calls())
        self.assertIn("::warning::", r.stdout)

    def test_open_already(self):
        self.device.chmod(0o666)
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.calls(), "")

    def test_no_device(self):
        self.device.unlink()
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("::error::this runner has no", r.stderr)

    def test_still_closed_after_all(self):
        r = self.run_script(KVM_WAIT="1", CHMOD_FAILS="1")
        self.assertEqual(r.returncode, 1)
        self.assertIn("may not write", r.stderr)


if __name__ == "__main__":
    unittest.main()
