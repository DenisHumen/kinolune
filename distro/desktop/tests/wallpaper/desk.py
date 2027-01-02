# SPDX-License-Identifier: MPL-2.0
"""What the scenes of live-wallpaper-test.sh share: pictures, windows, the log of the wallpaper (DIST-059)."""

import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import dbus
import gi
from PIL import Image

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

LOG = Path("/tmp/work/plasma.log")
OUT = Path("/out")
PLASMA = int(os.environ["PLASMA"])
PLUGIN = "org.kinolune.livewallpaper"
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
started = time.time()


def call(name, path, iface, method, args=None):
    return bus.call_sync(name, path, iface, method, args, None, Gio.DBusCallFlags.NONE, 20000, None)


def plasma(script):
    reply = call("org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell", "evaluateScript", GLib.Variant("(s)", (script,)))
    return reply.unpack()[0].strip()


def wallpaper(screen=0, **values):
    """As the views of the desktop do it (DSN-079): the plugin and its keys in one call."""
    kinds = {str: "s", bool: "b", int: "i"}
    values = {key: GLib.Variant(kinds[type(value)], value) for key, value in values.items()}
    call("org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell", "setWallpaper", GLib.Variant("(sa{sv}u)", (PLUGIN, values, screen)))


def kwin(script):
    with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False) as file:
        file.write(script)
    number = call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "loadScript", GLib.Variant("(ss)", (file.name, file.name))).unpack()[0]
    call("org.kde.KWin", f"/Scripting/Script{number}", "org.kde.kwin.Script", "run")
    call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "unloadScript", GLib.Variant("(s)", (file.name,)))


def window(name, act):
    """A plain window; ACT is what KWin does with it, as `w`."""
    code = (
        "import sys,gi;gi.require_version('Gtk','3.0');from gi.repository import Gtk,GLib;GLib.set_prgname(sys.argv[1]);"
        "w=Gtk.Window(title=sys.argv[1]);w.set_default_size(600,400);w.show_all();Gtk.main()"
    )
    process = subprocess.Popen([sys.executable, "-c", code, name], stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    change(name, act)
    return process


def change(name, act):
    kwin(f"const w = workspace.windowList().filter(w => w.resourceClass == {name!r}).pop(); if (w) {{ {act}; }}")


def grab(screen=None):
    """A screen, or all of them, in real pixels."""
    with tempfile.TemporaryFile() as file:
        fds = Gio.UnixFDList.new()
        handle = fds.append(file.fileno())
        options = {"native-resolution": GLib.Variant("b", True), "include-cursor": GLib.Variant("b", False)}
        if screen is None:
            method, args = "CaptureWorkspace", GLib.Variant("(a{sv}h)", (options, handle))
        else:
            method, args = "CaptureScreen", GLib.Variant("(sa{sv}h)", (screen, options, handle))
        reply, _ = bus.call_with_unix_fd_list_sync(
            "org.kde.KWin", "/org/kde/KWin/ScreenShot2", "org.kde.KWin.ScreenShot2", method, args, None, Gio.DBusCallFlags.NONE, 20000, fds, None
        )
        info = reply.unpack()[0]
        size = info["stride"] * info["height"]
        while os.fstat(file.fileno()).st_size < size:
            time.sleep(0.01)
        file.seek(0)
        raw = file.read(size)
    return Image.frombuffer("RGBX", (info["width"], info["height"]), raw, "raw", "RGBX", info["stride"], 1).convert("RGB")


def moon(screen):
    """The middle of a screen: the disc, no panel and no clock."""
    image = grab(screen)
    w, h = image.size
    return image.crop((w // 4, h // 8, 3 * w // 4, 3 * h // 4)).resize((480, 338))


def lines():
    return re.findall(r"^.*kinolune\.livewallpaper: (.*)$", LOG.read_text(errors="replace"), re.M)


def wait(what, seconds, since=0):
    """Until the wallpaper has written WHAT; the number of its lines then."""
    end = time.time() + seconds
    while time.time() < end:
        found = lines()
        for i, line in enumerate(found[since:], since):
            if re.search(what, line):
                return i + 1
        time.sleep(0.1)
    print("\n".join(lines()[-12:]))
    sys.exit(f"FAIL: no '{what}' in {seconds} s")


def system(service, path, method, *args):
    conn = dbus.bus.BusConnection("unix:path=/tmp/work/system-bus")
    return dbus.Interface(conn.get_object(service, path), "org.freedesktop.DBus.Mock").get_dbus_method(method)(*args)


def prop(service, path, iface, name, value):
    conn = dbus.bus.BusConnection("unix:path=/tmp/work/system-bus")
    obj = conn.get_object(service, path)
    dbus.Interface(obj, "org.freedesktop.DBus.Mock").UpdateProperties(iface, {name: value})


def decoders():
    """Open films and the threads that decode them, of plasmashell."""
    films = {os.readlink(f) for f in Path(f"/proc/{PLASMA}/fd").iterdir() if f.is_symlink() and os.path.exists(f) and "live-wallpaper" in os.readlink(f)}
    opened = sum("live-wallpaper" in os.readlink(f) and os.readlink(f).endswith("webm") for f in Path(f"/proc/{PLASMA}/fd").iterdir() if f.is_symlink())
    return opened, films


def cpu(seconds):
    """Per cent of one core plasmashell takes."""
    tick = os.sysconf("SC_CLK_TCK")

    def used():
        fields = Path(f"/proc/{PLASMA}/stat").read_text().rsplit(")", 1)[1].split()
        return (int(fields[11]) + int(fields[12])) / tick

    a, at = used(), time.time()
    time.sleep(seconds)
    return 100 * (used() - a) / (time.time() - at)


def memory():
    """Memory of plasmashell in MB (PSS)."""
    return int(re.search(r"^Pss:\s+(\d+)", Path(f"/proc/{PLASMA}/smaps_rollup").read_text(), re.M)[1]) // 1024


def ready():
    for _ in range(400):
        try:
            if "ready" in plasma("if (panels().length) print('ready')"):
                return
        except GLib.Error:
            pass
        time.sleep(0.1)
    sys.exit("plasmashell has no panel after 40 seconds")


def ok(text):
    print(f"ok {time.time() - started:5.1f} s  {text}")
