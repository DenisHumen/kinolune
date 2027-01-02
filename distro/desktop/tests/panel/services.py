# SPDX-License-Identifier: MPL-2.0
"""A system bus of its own with a network, Bluetooth, power and a login (DSN-078).

"on": a battery and a wired network. "home": a computer that stands at home, with devices of
Bluetooth, power profiles and, on the bus of the person, what home.py pretends.

They are pretended by python-dbusmock: enough for the signs in the panel and for the
popups to open, not for what they do. What was asked of them is in services.log.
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

    home = os.environ.get("SERVICES") == "home"
    login = start("logind", "org.freedesktop.login1", "/org/freedesktop/login1")
    if login:
        login.AddSession("1", "seat0", 1000, "viewer", True)
    if home:
        start("upower_power_profiles_daemon", "org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles")
    power = start("upower", "org.freedesktop.UPower", "/org/freedesktop/UPower")
    if power and not home:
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
            net.AddAccessPoint(wifi, f"ap{i}", ssid, f"00:23:F8:7E:12:B{i}", 2, 5240, 54000, strength, 0x188)  # WPA2 with a password
        net.SetProperty(wifi, f"{nm}.Device.Wireless", "WirelessCapabilities", dbus.UInt32(0x3F, variant_level=1))
        settings = dbus.Interface(conn.get_object(nm, f"{top}/Settings"), f"{nm}.Settings")
        wired = settings.AddConnection({"connection": {"id": "Wired", "type": "802-3-ethernet", "interface-name": "enp1s0"},
                                        "802-3-ethernet": {"auto-negotiate": True}})  # fmt: skip
        net.SetProperty(wire, f"{nm}.Device", "AvailableConnections", dbus.Array([wired], signature="o", variant_level=1))
        active = net.AddActiveConnection([wire], wired, "/", "wired", 2)
        for key, value in (("Type", "802-3-ethernet"), ("Id", "Wired")):  # the mock leaves a variant in a variant
            net.SetProperty(active, f"{nm}.Connection.Active", key, value)
        # Plasma looks for these to know what the computer is connected through; the mock has none.
        for key, value in (("PrimaryConnection", active), ("ActivatingConnection", "/"), ("PrimaryConnectionType", "802-3-ethernet")):
            net.AddProperty(nm, key, value if key.endswith("Type") else dbus.ObjectPath(value))
        net.SetGlobalConnectionState(70)
        net.SetConnectivity(4)
    blue = start("bluez5", "org.bluez", "/")
    if blue:
        mock = dbus.Interface(conn.get_object("org.bluez", "/org/bluez"), "org.bluez.Mock")
        mock.AddAdapter("hci0", "computer")
        # Plasma waits for this one before it believes in Bluetooth at all.
        conn.get_object("org.bluez", "/org/bluez").AddObject("/org/bluez/profiles", "org.bluez.ProfileManager1", {},
                                                             dbus.Array([], signature="(ssss)"), dbus_interface=dbusmock.MOCK_IFACE)  # fmt: skip
        adapter = conn.get_object("org.bluez", "/org/bluez/hci0")
        adapter.UpdateProperties("org.bluez.Adapter1", {"Powered": True}, dbus_interface=dbusmock.MOCK_IFACE)
        for i, (name, icon, kind, connected) in enumerate((("Remote", "input-keyboard", 0x540, home), ("Gamepad", "input-gaming", 0x508, home),
                                                           ("Headphones", "audio-headphones", 0x418, False))):  # fmt: skip
            address = f"11:22:33:44:55:6{i}"
            path = mock.AddDevice("hci0", address, name)
            device = conn.get_object("org.bluez", path)
            device.UpdateProperties("org.bluez.Device1", {"Paired": True, "Trusted": True, "Icon": icon, "Class": dbus.UInt32(kind),
                                                          "Connected": connected}, dbus_interface=dbusmock.MOCK_IFACE)  # fmt: skip
    (WORK / "services").touch()
    bus.wait()


main()
