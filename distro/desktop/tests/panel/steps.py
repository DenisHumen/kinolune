# SPDX-License-Identifier: MPL-2.0
"""What a person does on the desktop of tests/panel-shots.sh: windows, pointer, keys, pictures (DSN-078).

Input goes through the fake input protocol of KWin, pictures come from its screenshot
service, so nothing here knows how the panel is made.
"""

import json
import os
import re
import shlex
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib  # noqa: E402
from PIL import Image  # noqa: E402

Atspi.set_timeout(15000, 15000)  # milliseconds; the second while a program starts

OUT = Path("/out")
HERE = Path(__file__).parent
SCALE = float(os.environ["SCALE"])
WIDTH, HEIGHT = (round(int(v) / SCALE) for v in os.environ["SIZE"].split("x"))
BUTTONS = {"left": 0x110, "right": 0x111, "middle": 0x112}
# Numbers of linux/input-event-codes.h.
KEYS = dict(zip("1234567890", range(2, 12))) | dict(zip("qwertyuiop", range(16, 26))) | dict(zip("asdfghjkl", range(30, 39)))
KEYS |= dict(zip("zxcvbnm", range(44, 51))) | {
    "escape": 1, "backspace": 14, "tab": 15, "return": 28, "ctrl": 29, "shift": 42, "alt": 56, "space": 57,
    "up": 103, "left": 105, "right": 106, "down": 108, "delete": 111, "home": 102, "end": 107, "meta": 125, "menu": 127,
    "volumeup": 115, "volumedown": 114, "mute": 113, "playpause": 164,
}  # fmt: skip
bus = Gio.bus_get_sync(Gio.BusType.SESSION)


def call(name: str, path: str, iface: str, method: str, args: GLib.Variant | None = None, timeout: int = 20000):
    return bus.call_sync(name, path, iface, method, args, None, Gio.DBusCallFlags.NONE, timeout, None)


class Input:
    """A Wayland client of org_kde_kwin_fake_input and nothing else."""

    def __init__(self) -> None:
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(f"{os.environ['XDG_RUNTIME_DIR']}/{os.environ['WAYLAND_DISPLAY']}")
        self.send(1, 1, struct.pack("I", 2))  # wl_display.get_registry
        self.send(1, 0, struct.pack("I", 3))  # wl_display.sync
        data, name = b"", 0
        while True:
            data += self.sock.recv(65536)
            done = False
            while len(data) >= 8:
                obj, head = struct.unpack("II", data[:8])
                size = head >> 16
                if len(data) < size:
                    break
                body, data = data[8:size], data[size:]
                if obj == 2 and head & 0xFFFF == 0:
                    length = struct.unpack("I", body[4:8])[0]
                    if body[8 : 8 + length - 1] == b"org_kde_kwin_fake_input":
                        name = struct.unpack("I", body[:4])[0]
                done = done or obj == 3
            if done:
                break
        if not name:
            sys.exit("KWin has no fake input")
        self.send(2, 0, struct.pack("I", name) + self.text("org_kde_kwin_fake_input") + struct.pack("II", 4, 4))
        self.send(4, 0, self.text("test") + self.text("pictures"))
        # KWin speaks to every client; nobody reads it here.
        threading.Thread(target=self.drain, daemon=True).start()

    def drain(self) -> None:
        while self.sock.recv(65536):
            pass

    @staticmethod
    def text(value: str) -> bytes:
        raw = value.encode() + b"\0"
        return struct.pack("I", len(raw)) + raw + b"\0" * (-len(raw) % 4)

    def send(self, obj: int, opcode: int, body: bytes = b"") -> None:
        self.sock.sendall(struct.pack("II", obj, (len(body) + 8) << 16 | opcode) + body)

    def move(self, x: float, y: float) -> None:
        self.send(4, 9, struct.pack("ii", round(x * 256), round(y * 256)))

    def button(self, code: int, down: bool) -> None:
        self.send(4, 2, struct.pack("II", code, down))

    def wheel(self, value: float) -> None:
        self.send(4, 3, struct.pack("Ii", 0, round(value * 256)))

    def key(self, code: int, down: bool) -> None:
        self.send(4, 10, struct.pack("II", code, down))

    def touch(self, x: float, y: float, seconds: float) -> None:
        self.send(4, 4, struct.pack("Iii", 1, round(x * 256), round(y * 256)))
        self.send(4, 8)
        time.sleep(seconds)
        self.send(4, 6, struct.pack("I", 1))
        self.send(4, 8)


def place(text: str) -> tuple[float, float]:
    x, y = (float(v) for v in text.split(","))
    return x + WIDTH * (x < 0), y + HEIGHT * (y < 0)


def grab() -> Image.Image:
    """The whole screen in real pixels."""
    # A file, not a pipe: KWin writes it before it answers on a small machine, after it on a big one.
    with tempfile.TemporaryFile() as file:
        fds = Gio.UnixFDList.new()
        options = {"native-resolution": GLib.Variant("b", True), "include-cursor": GLib.Variant("b", False)}
        reply, _ = bus.call_with_unix_fd_list_sync(
            "org.kde.KWin", "/org/kde/KWin/ScreenShot2", "org.kde.KWin.ScreenShot2", "CaptureWorkspace",
            GLib.Variant("(a{sv}h)", (options, fds.append(file.fileno()))), None, Gio.DBusCallFlags.NONE, 20000, fds, None,
        )  # fmt: skip
        info = reply.unpack()[0]
        size = info["stride"] * info["height"]
        for _ in range(200):
            if os.fstat(file.fileno()).st_size >= size:
                break
            time.sleep(0.02)
        file.seek(0)
        raw = file.read(size)
    return Image.frombuffer("RGBX", (info["width"], info["height"]), raw, "raw", "RGBX", info["stride"], 1).convert("RGB")


def still(seconds: float = 12) -> Image.Image:
    """The screen when nothing moves on it any more."""
    last, end = grab(), time.time() + seconds
    while time.time() < end:
        time.sleep(0.35)
        now = grab()
        if now.tobytes() == last.tobytes():
            return now
        last = now
    return last


def shot(name: str, part: str | None) -> None:
    image = still()
    if part == "panel":
        part = f"0,-88,{WIDTH}x88"
    if part:
        at, size = part.rsplit(",", 1)
        (x, y), (w, h) = place(at), (float(v) for v in size.split("x"))
        image = image.crop(tuple(round(v * SCALE) for v in (x, y, x + w, y + h)))
    image.save(OUT / f"{name}.png")
    print("picture", name, image.size)


def quick(args: list[str]) -> None:
    """KEY X,Y [TIMES]: milliseconds from the key to the first picture that is another one there"""
    pointer, (x, y), took = Input(), place(args[1]), []
    box = tuple(round(v) for v in (x, y)) + (8, 8)

    def patch() -> bytes:
        with tempfile.TemporaryFile() as file:
            fds = Gio.UnixFDList.new()
            reply, _ = bus.call_with_unix_fd_list_sync(
                "org.kde.KWin", "/org/kde/KWin/ScreenShot2", "org.kde.KWin.ScreenShot2", "CaptureArea",
                GLib.Variant("(iiuua{sv}h)", (*box, {}, fds.append(file.fileno()))), None, Gio.DBusCallFlags.NONE, 20000, fds, None,
            )  # fmt: skip
            size = reply.unpack()[0]["stride"] * reply.unpack()[0]["height"]
            while os.fstat(file.fileno()).st_size < size:
                time.sleep(0.001)
            file.seek(0)
            return file.read(size)

    for _ in range(int(args[2]) if len(args) > 2 else 5):
        still()
        before, code, started = patch(), KEYS[args[0].lower()], time.monotonic()
        pointer.key(code, True)
        pointer.key(code, False)
        while patch() == before and time.monotonic() - started < 5:
            pass
        took.append(round(1000 * (time.monotonic() - started)))
        time.sleep(0.6)
        pointer.key(KEYS["escape"], True)
        pointer.key(KEYS["escape"], False)
        time.sleep(1.2)
    print("quick", args[0], *took, "ms")


def film(args: list[str]) -> None:
    """NAME SECONDS [X,Y,WxH]: pictures one after another as fast as they come, NAME-000.png ...

    With --pace 0.1 the motion is ten times slower, so ten pictures a second show it at a hundred.
    """
    name, end = args[0], time.time() + float(args[1])
    at, size = (args[2] if len(args) > 2 else f"0,-88,{WIDTH}x88").rsplit(",", 1)
    (x, y), (w, h) = place(at), (float(v) for v in size.split("x"))
    box = tuple(round(v * SCALE) for v in (x, y, x + w, y + h))
    started, count, times = time.time(), 0, []
    while time.time() < end:
        times.append(round(time.time() - started, 4))
        grab().crop(box).save(OUT / f"{name}-{count:03}.png", compress_level=1)
        count += 1
    (OUT / f"{name}.times").write_text("\n".join(map(str, times)))  # to make a video of them
    print("film", name, count, f"pictures, {count / (time.time() - started):.1f} a second")


def spent(name: str) -> tuple[float, int]:
    """Seconds of the processor and megabytes of memory of a program so far."""
    for folder in Path("/proc").glob("[0-9]*"):
        try:
            if (folder / "comm").read_text().strip() == name:
                fields = (folder / "stat").read_text().rsplit(")", 1)[1].split()
                memory = re.search(r"^Pss:\s+(\d+)", (folder / "smaps_rollup").read_text(), re.M)
                return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK"), int(memory[1]) // 1024 if memory else 0
        except OSError:
            continue
    return 0, 0


def cost(args: list[str]) -> None:
    """NAME SECONDS [go]: what KWin and Plasma take in that time; "go": while the view changes to and fro"""
    log, end = Path("/tmp/work/plasma.log"), float(args[1])
    frames = lambda: log.read_text(errors="replace").count("frame rendered")  # noqa: E731
    before, drawn, started = [spent("kwin_wayland"), spent("plasmashell")], frames(), time.time()
    turn = 0
    while time.time() - started < end:
        if len(args) > 2:
            turn += 1
            call("org.kinolune.Panel", "/Panel", "org.kinolune.Panel", "setView", GLib.Variant("(s)", (["panel", "islands"][turn % 2],)))
            time.sleep(0.7)
        else:
            time.sleep(0.5)
    took, after = time.time() - started, [spent("kwin_wayland"), spent("plasmashell")]
    line = ", ".join(f"{n} {100 * (b[0] - a[0]) / took:.1f} % {b[1]} MB" for n, a, b in zip(("kwin", "plasma"), before, after))
    print(f"cost {args[0]}: {line}, {(frames() - drawn) / took:.1f} frames a second")


def kwin(script: str) -> None:
    with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False) as file:
        file.write(script)
    number = call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "loadScript",
                  GLib.Variant("(ss)", (file.name, file.name))).unpack()[0]  # fmt: skip
    call("org.kde.KWin", f"/Scripting/Script{number}", "org.kde.kwin.Script", "run")
    call("org.kde.KWin", "/Scripting", "org.kde.kwin.Scripting", "unloadScript", GLib.Variant("(s)", (file.name,)))


def window(args: list[str]) -> None:
    """A plain window that calls itself the named program: ID [max|full|min|X,Y,WxH] [PICTURE|#colour] [title=...]"""
    ident, where, fill, title = args[0], "", "#ffffff", args[0]
    for arg in args[1:]:
        if arg.startswith("title="):
            title = arg[6:]
        elif arg in ("max", "full", "min") or re.fullmatch(r"-?[\d.]+,-?[\d.]+,\d+x\d+", arg):
            where = arg
        else:
            fill = arg
    subprocess.Popen([sys.executable, HERE / "window.py", ident, title, fill], stderr=subprocess.DEVNULL)
    time.sleep(1.2)
    act = {"max": "w.setMaximize(true, true)", "full": "w.fullScreen = true", "min": "w.minimized = true", "": ""}.get(where)
    if act is None:
        at, size = where.rsplit(",", 1)
        (x, y), (w, h) = place(at), size.split("x")
        act = f"w.frameGeometry = {{x: {x}, y: {y}, width: {w}, height: {h}}}"
    kwin(f"const w = workspace.windowList().filter(w => w.resourceClass == {ident!r}).pop(); if (w) {{ {act}; }}")
    time.sleep(0.4)


def plasma(script: str) -> str:
    return call("org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell", "evaluateScript",
                GLib.Variant("(s)", (script,))).unpack()[0]  # fmt: skip


def accessible(node=None, depth: int = 0, program: str = "plasmashell"):
    """Everything of a program on the screen that a screen reader can name."""
    if node is None:
        desktop = Atspi.get_desktop(0)
        for i in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(i)
            if app and app.get_name() == program:
                yield from accessible(app)
        return
    try:
        count = node.get_child_count()
    except GLib.Error:
        return
    yield node, depth
    for i in range(min(count, 200)):
        try:
            child = node.get_child_at_index(i)
        except GLib.Error:
            continue
        if child and child.get_state_set().contains(Atspi.StateType.SHOWING):
            yield from accessible(child, depth + 1)


def press(name: str) -> None:
    """A button of Plasma by its name, or of another program: @kwrite Discard"""
    program, _, rest = name[1:].partition(" ") if name.startswith("@") else ("plasmashell", "", name)
    name = rest
    for node, _ in accessible(program=program):
        action = node.get_action_iface()
        if name.lower() in (node.get_name() or "").lower() and action and action.get_n_actions():
            action.do_action(0)
            return
    sys.exit(f"nothing on the screen is called {name}")


def fill(text: str) -> None:
    """Text in any language into the field with the focus, as an input method or a screen reader puts it."""
    for node, _ in accessible():
        if node.get_state_set().contains(Atspi.StateType.FOCUSED) and node.get_state_set().contains(Atspi.StateType.EDITABLE):
            Atspi.EditableText.set_text_contents(node, text)
            return
    sys.exit("no field has the focus")


def names(filter_: str) -> None:
    still()
    for node, depth in accessible():
        name, role = node.get_name(), node.get_role_name()
        if name and filter_.lower() in f"{name} {node.get_description()}".lower():
            box = node.get_component_iface()
            where = box.get_extents(Atspi.CoordType.WINDOW) if box else None
            at = f"{where.x},{where.y} {where.width}x{where.height}" if where else ""
            print(f"{'  ' * depth}{role}: {name} | {node.get_description() or ''} | {at}")


def badge(args: list[str]) -> None:
    """ID [count=3] [progress=0.6] [urgent]: what a program tells about itself; "ID" alone takes it back"""
    said = dict(a.partition("=")[::2] for a in args[1:])
    bus.emit_signal(None, "/program", "com.canonical.Unity.LauncherEntry", "Update", GLib.Variant("(sa{sv})", (
        f"application://{args[0]}.desktop", {
            "count": GLib.Variant("x", int(said.get("count", 0))), "count-visible": GLib.Variant("b", "count" in said),
            "progress": GLib.Variant("d", float(said.get("progress", 0))), "progress-visible": GLib.Variant("b", "progress" in said),
            "urgent": GLib.Variant("b", "urgent" in said),
        })))  # fmt: skip


def state(args: list[str]) -> None:
    """What our app writes for the panel: none, child, off, empty, ready, or title=Sintel line= part=0.4 minutes=8 picture=FILE"""
    folder = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "kinolune"
    folder.mkdir(parents=True, exist_ok=True)
    said = dict(a.split("=", 1) for a in args if "=" in a)
    titles = {"id": "film-1", "title": said.get("title"), "line": said.get("line"), "part": float(said.get("part", 0.4)),
              "minutes": int(said.get("minutes", 8)), "picture": said.get("picture"), "link": "kinolune://play/film-1"}  # fmt: skip
    files = {
        "continue.json": {"version": 1, "titles": [titles]} if said else None,
        "panel.json": None if "none" in args else {
            "version": 1, "slot": args[0] if args[0] in ("child", "off") else "shown", "library": "empty" if "empty" in args else "ready"},
    }  # fmt: skip
    for name, content in files.items():
        if content is None:
            (folder / name).unlink(missing_ok=True)
        else:
            (folder / "new").write_text(json.dumps(content))
            (folder / "new").rename(folder / name)
    time.sleep(0.4)


def step(line: str, pointer: Input) -> None:
    what, _, rest = line.partition(" ")
    args = shlex.split(rest) if what not in ("type", "fill", "run", "press", "names") else []
    if what == "shot":
        shot(args[0], args[1] if len(args) > 1 else None)
    elif what == "pixel":
        x, y = place(args[0])
        print("pixel", args[0], *still().getpixel((round(x * SCALE), round(y * SCALE))))
    elif what == "window":
        window(args)
    elif what == "close":
        kwin(f"workspace.windowList().filter(w => w.resourceClass == {args[0]!r}).forEach(w => w.closeWindow())")
    elif what in ("max", "place"):
        # A window that is open already: "max systemsettings", "place systemsettings 200,80,1000x900"
        act = "w.setMaximize(true, true)"
        if what == "place":
            at, size = args[1].rsplit(",", 1)
            (x, y), (w, h) = place(at), size.split("x")
            act = f"w.frameGeometry = {{x: {x}, y: {y}, width: {w}, height: {h}}}"
        kwin(f"workspace.windowList().filter(w => w.resourceClass == {args[0]!r}).forEach(w => {{ {act}; }})")
    elif what in ("click", "down", "up"):
        button = BUTTONS[args[0]] if args[0] in BUTTONS else BUTTONS["left"]
        pointer.move(*place(args[-1]))
        time.sleep(0.15)
        if what != "up":
            pointer.button(button, True)
            time.sleep(0.08)
        if what != "down":
            pointer.button(button, False)
    elif what == "move":
        x, y = place(args[0])
        pointer.move(x + 3, y)
        time.sleep(0.05)
        pointer.move(x, y)
    elif what == "touch":
        pointer.touch(*place(args[0]), float(args[1]) if len(args) > 1 else 0.08)
    elif what == "wheel":
        pointer.move(*place(args[0]))
        time.sleep(0.1)
        pointer.wheel(15 * float(args[1]))
    elif what == "key":
        # A popup that closes needs a moment, or the next press counts as the one that closed it.
        for chord in args:
            codes = [KEYS[key] for key in chord.lower().split("+")]
            for code in codes:
                pointer.key(code, True)
                time.sleep(0.03)
            for code in reversed(codes):
                pointer.key(code, False)
            time.sleep(0.5 if chord.lower() == "escape" else 0.12)
    elif what == "type":
        for char in rest:
            code = KEYS["space" if char == " " else char]
            pointer.key(code, True)
            pointer.key(code, False)
            time.sleep(0.04)
    elif what == "fill":
        fill(rest)
    elif what == "view":
        # panel, islands ...: what the settings do
        call("org.kinolune.Panel", "/Panel", "org.kinolune.Panel", "setView", GLib.Variant("(s)", (args[0],)))
    elif what == "glass":
        call("org.kinolune.Panel", "/Panel", "org.kinolune.Panel", "setGlass", GLib.Variant("(s)", (args[0],)))
    elif what == "wall":
        path = args[0] if "/" in args[0] else f"/usr/share/wallpapers/{args[0]}/"
        plasma("desktops().forEach(d => { d.wallpaperPlugin = 'org.kde.image'; d.currentConfigGroup = ['Wallpaper', "
               f"'org.kde.image', 'General']; d.writeConfig('Image', 'file://{path}'); }})")  # fmt: skip
        time.sleep(0.8)
    elif what == "cost":
        cost(args)
    elif what == "film":
        film(args)
    elif what == "badge":
        badge(args)
    elif what == "state":
        state(args)
    elif what == "player":
        # NAME title=Sintel length=888 ...; "player NAME stop" ends it
        subprocess.run(["pkill", "-f", f"player.py {args[0]}"], check=False)
        if "stop" not in args:
            subprocess.Popen([sys.executable, HERE / "player.py", *args])
        time.sleep(0.6)
    elif what == "drag":
        # FROM TO [hold]: with the left button, in small steps; "hold" keeps it down
        (x, y), (to_x, to_y) = place(args[0]), place(args[1])
        pointer.move(x, y)
        time.sleep(0.15)
        pointer.button(BUTTONS["left"], True)
        for i in range(1, 21):
            pointer.move(x + (to_x - x) * i / 20, y + (to_y - y) * i / 20)
            time.sleep(0.02)
        if "hold" not in args:
            pointer.button(BUTTONS["left"], False)
    elif what == "quick":
        quick(args)
    elif what == "press":
        press(rest)
    elif what == "names":
        names(rest)
    elif what == "script":
        path = Path(args[0])
        print(plasma(path.read_text() if path.is_file() else rest))
    elif what == "run":
        subprocess.Popen(rest, shell=True, stdout=sys.stdout, stderr=subprocess.STDOUT)
        time.sleep(0.5)
    elif what == "sh":
        subprocess.run(rest, shell=True, check=True)
    elif what == "sleep":
        time.sleep(float(args[0]))
    else:
        sys.exit(f"no such step: {line}")
    time.sleep(0.25)


def main() -> None:
    for _ in range(300):
        try:
            if "ready" in plasma("if (panels().length) print('ready')"):
                break
        except GLib.Error:
            pass
        time.sleep(0.1)
    else:
        sys.exit("plasmashell has no panel after 30 seconds")
    # The panel is on the screen when its zone is no longer one even colour.
    for _ in range(100):
        strip = grab().crop((0, round((HEIGHT - 56) * SCALE), round(WIDTH * SCALE), round(HEIGHT * SCALE)))
        if len(strip.getcolors(strip.width * strip.height)) > 200:
            break
        time.sleep(0.1)
    time.sleep(1)
    still()
    pointer = Input()
    # The programs learn that there is a pointer and a touch screen from the first event, and lose it.
    pointer.touch(WIDTH / 2, HEIGHT / 3, 0.05)
    pointer.move(WIDTH / 2, HEIGHT / 3)
    time.sleep(0.5)
    for line in sys.argv[1:]:
        step(line, pointer)


main()
