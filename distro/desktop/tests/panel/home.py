# SPDX-License-Identifier: MPL-2.0
"""What "--services home" of panel-shots.sh pretends on the bus of the person (DSN-078).

The brightness of a television, two programs in the tray and the server of this computer with
two people watching. What the panel asks of them is printed: home.log.
"""

import http.server
import json
import threading

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

DBusGMainLoop(set_as_default=True)
PROPERTIES = "org.freedesktop.DBus.Properties"
SCREENS = "org.kde.ScreenBrightness"
ITEM = "org.kde.StatusNotifierItem"


class Server(http.server.BaseHTTPRequestHandler):
    def do_GET(self) -> None:  # noqa: N802
        body = json.dumps({"busy": True, "sessions": 2, "reason": "playback"}).encode()
        known = self.path == "/api/v1/system/activity"
        self.send_response(200 if known else 404)
        self.end_headers()
        self.wfile.write(body if known else b"")


class Object(dbus.service.Object):
    """An object with properties."""

    def __init__(self, bus, path: str, values: dict) -> None:
        super().__init__(bus, path)
        self.values = values

    @dbus.service.method(PROPERTIES, in_signature="ss", out_signature="v")
    def Get(self, iface, name):  # noqa: N802
        return self.values[iface][name]

    @dbus.service.method(PROPERTIES, in_signature="s", out_signature="a{sv}")
    def GetAll(self, iface):  # noqa: N802
        return self.values.get(iface, {})


class Screens(Object):
    @dbus.service.method(SCREENS, in_signature="iu")
    def AdjustBrightnessStep(self, step, flags) -> None:  # noqa: N802
        print("brightness step", step, flush=True)

    @dbus.service.method(SCREENS, in_signature="siu")
    def SetBrightness(self, name, value, flags) -> None:  # noqa: N802
        self.put(name, value, "", "")

    @dbus.service.method(SCREENS, in_signature="sius")
    def SetBrightnessWithContext(self, name, value, flags, context) -> None:  # noqa: N802
        self.put(name, value, "", context)

    def put(self, name, value, client, context) -> None:
        print("brightness", name, int(value), flush=True)
        display.values[f"{SCREENS}.Display"]["Brightness"] = dbus.Int32(value)
        self.BrightnessChanged(name, value, client, context)

    @dbus.service.signal(SCREENS, signature="siss")
    def BrightnessChanged(self, name, value, client, context) -> None:  # noqa: N802
        pass


class Program(Object):
    @dbus.service.method(ITEM, in_signature="ii")
    def Activate(self, x, y) -> None:  # noqa: N802
        print("open", self.values[ITEM]["Title"], flush=True)

    @dbus.service.method(ITEM, in_signature="ii")
    def SecondaryActivate(self, x, y) -> None:  # noqa: N802
        print("second", self.values[ITEM]["Title"], flush=True)

    @dbus.service.method(ITEM, in_signature="s")
    def ProvideXdgActivationToken(self, token) -> None:  # noqa: N802
        pass

    @dbus.service.method(ITEM, in_signature="ii")
    def ContextMenu(self, x, y) -> None:  # noqa: N802
        print("menu", self.values[ITEM]["Title"], flush=True)


threading.Thread(target=http.server.HTTPServer(("127.0.0.1", 8487), Server).serve_forever, daemon=True).start()

bus = dbus.SessionBus()
display = Object(
    bus,
    "/org/kde/ScreenBrightness/display0",
    {f"{SCREENS}.Display": {"Label": "TV", "IsInternal": False, "Brightness": dbus.Int32(8000), "MaxBrightness": dbus.Int32(10000)}},
)
names = dbus.Array(["display0"], signature="s")
screens = Screens(bus, "/org/kde/ScreenBrightness", {SCREENS: {"DisplaysDBusNames": names}})
owned = [dbus.service.BusName(SCREENS, bus)]

kept = []
for number, (ident, title, icon, news) in enumerate(
    (("telegram", "Telegram", "internet-chat", "2"), ("qbittorrent", "qBittorrent", "folder-download", "3 <b>torrents</b><br>1 MB/s"))
):
    own = dbus.SessionBus(private=True)
    service = f"{ITEM}-{100 + number}-1"
    kept.append(dbus.service.BusName(service, own))
    tip = dbus.Struct((icon, dbus.Array([], signature="(iiay)"), title, news), signature="sa(iiay)ss")
    kept.append(
        Program(own, "/StatusNotifierItem", {ITEM: {
            "Category": "ApplicationStatus", "Id": ident, "Title": title, "Status": "Active", "WindowId": dbus.Int32(0),
            "IconName": icon, "ToolTip": tip, "ItemIsMenu": False, "Menu": dbus.ObjectPath("/NO_DBUSMENU"),
        }})  # fmt: skip
    )

    def register(service=service) -> bool:
        try:
            watcher = bus.get_object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
            watcher.RegisterStatusNotifierItem(service, dbus_interface="org.kde.StatusNotifierWatcher")
        except dbus.DBusException:
            return True  # Plasma is not there yet
        return False

    GLib.timeout_add(500, register)
GLib.MainLoop().run()
