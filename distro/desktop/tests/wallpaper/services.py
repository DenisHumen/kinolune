# SPDX-License-Identifier: MPL-2.0
"""A system bus of its own with a power supply and power profiles that the test can change (DIST-059)."""

import os
import subprocess
import sys
import time
from pathlib import Path

import dbus
import dbusmock

WORK = Path("/tmp/work")
ADDRESS = f"unix:path={WORK}/system-bus"
CONF = f"""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>system</type><listen>{ADDRESS}</listen><policy context="default">
<allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>"""

(WORK / "bus.conf").write_text(CONF)
bus = subprocess.Popen(["dbus-daemon", "--nofork", f"--config-file={WORK}/bus.conf"])
while not (WORK / "system-bus").exists():
    time.sleep(0.05)
os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = ADDRESS
conn = dbus.SystemBus()
for template, name in (("upower", "org.freedesktop.UPower"), ("upower_power_profiles_daemon", "org.freedesktop.UPower.PowerProfiles")):
    subprocess.Popen([sys.executable, "-m", "dbusmock", "--system", "--template", template])
    for _ in range(100):
        if conn.name_has_owner(name):
            break
        time.sleep(0.05)
    else:
        print("no", template)
assert dbusmock
bus.wait()
