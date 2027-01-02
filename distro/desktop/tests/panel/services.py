# SPDX-License-Identifier: MPL-2.0
"""A system bus of its own with a wired network, a battery and Bluetooth (DSN-078).

They are pretended by python-dbusmock: enough for the signs in the panel and for the
popups to open, not for what they do.
"""

import os
import subprocess
import sys
import time
from pathlib import Path

import dbus
import dbusmock

WORK = Path("/tmp/work")
ADDRESS = f"unix:path={WORK}/system-bus"
CONF = """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>system</type><listen>%s</listen><policy context="default">
<allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>"""


def main() -> None:
    (WORK / "bus.conf").write_text(CONF % ADDRESS)
    bus = subprocess.Popen(["dbus-daemon", "--nofork", f"--config-file={WORK}/bus.conf"])
    while not (WORK / "system-bus").exists():
        time.sleep(0.05)
    os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = ADDRESS
    conn = dbus.SystemBus()

    def start(template: str, name: str, path: str) -> dbus.Interface | None:
        subprocess.Popen([sys.executable, "-m", "dbusmock", "--system", "--template", template])
        for _ in range(100):
            if conn.name_has_owner(name):
                return dbus.Interface(conn.get_object(name, path), dbusmock.MOCK_IFACE)
            time.sleep(0.05)
        print("no", template)
        return None

    power = start("upower", "org.freedesktop.UPower", "/org/freedesktop/UPower")
    if power:
        power.AddDischargingBattery("BAT0", "Battery", 62.0, 7200)
    # Without it the session has nothing that could turn the computer off, and no leave screen.
    start("logind", "org.freedesktop.login1", "/org/freedesktop/login1")
    nm = "org.freedesktop.NetworkManager"
    top = "/org/freedesktop/NetworkManager"
    net = start("networkmanager", nm, top)
    if net:
        wire = net.AddEthernetDevice("mock_eth", "enp1s0", 100)
        net.SetProperty(wire, f"{nm}.Device.Wired", "Carrier", dbus.Boolean(True, variant_level=1))
        net.SetProperty(wire, f"{nm}.Device.Wired", "Speed", dbus.UInt32(1000, variant_level=1))
        wifi = net.AddWiFiDevice("mock_wifi", "wlp2s0", 30)
        for i, (ssid, strength) in enumerate((("Living room", 82), ("Neighbour", 41))):
            net.AddAccessPoint(wifi, f"ap{i}", ssid, f"00:23:F8:7E:12:B{i}", 2, 5240, 54000, strength, 0x100)
        settings = dbus.Interface(conn.get_object(nm, f"{top}/Settings"), f"{nm}.Settings")
        wired = settings.AddConnection({"connection": {"id": "Wired", "type": "802-3-ethernet", "interface-name": "enp1s0"},
                                        "802-3-ethernet": {"auto-negotiate": True}})  # fmt: skip
        active = net.AddActiveConnection([wire], wired, "/", "wired", 2)
        for key in ("PrimaryConnection", "ActivatingConnection"):
            value = active if key == "PrimaryConnection" else "/"
            net.SetProperty(top, nm, key, dbus.ObjectPath(value, variant_level=1))
        net.SetGlobalConnectionState(70)
    blue = start("bluez5", "org.bluez", "/")
    if blue:
        dbus.Interface(conn.get_object("org.bluez", "/org/bluez"), "org.bluez.Mock").AddAdapter("hci0", "computer")
    bus.wait()


main()
