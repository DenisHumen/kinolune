#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""QA-019: drives Kinolune in the iPhone and iPad simulator. See README.md."""
import argparse
import datetime
import json
import os
import pathlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = pathlib.Path(os.environ.get("KINOLUNE_QA_DIR", pathlib.Path.home() / "Library/Caches/kinolune-qa")) / "ios"
STATE = ROOT / "state.json"
BUNDLE = "app.kinolune"
PORT = int(os.environ.get("KSIM_PORT", "8127"))
CRASHES = pathlib.Path.home() / "Library/Logs/DiagnosticReports"
MODELS = {"iphone": "iPhone 17", "ipad": "iPad Pro 11-inch (M5)"}
# XCUIElement.ElementType
TYPES = {1: "other", 2: "application", 4: "window", 7: "alert", 9: "button", 19: "keyboard", 20: "key", 40: "switch",
         42: "link", 43: "image", 45: "searchfield", 46: "scrollview", 48: "text", 49: "textfield",
         50: "securetextfield", 52: "textview", 39: "slider", 75: "cell"}
PRESSABLE = {"button", "switch", "link", "textfield", "securetextfield", "searchfield", "textview", "slider", "cell", "key"}
ERRORS = re.compile(r"\[ERROR|EXCEPTION CAUGHT|Unhandled Exception|RenderFlex overflowed|panicked at")


def fail(text):
    record(f"FAIL {text}")
    sys.exit(f"FAIL: {text}")


def sh(*command, check=True, **options):
    done = subprocess.run(command, capture_output=True, text=True, **options)
    if check and done.returncode:
        sys.exit(f"{' '.join(map(str, command[:4]))}: {(done.stderr or done.stdout).strip()[-800:]}")
    return done.stdout


def simctl(*command, **options):
    return sh("xcrun", "simctl", *command, **options)


def state():
    try:
        return json.loads(STATE.read_text())
    except FileNotFoundError:
        sys.exit("no run: ksim.py start --app <Runner.app>")


def save(**values):
    old = json.loads(STATE.read_text()) if STATE.exists() else {}
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps({**old, **values}, indent=1))


def record(text):
    if STATE.exists():
        run = pathlib.Path(json.loads(STATE.read_text())["run"])
        with open(run / "steps.md", "a", encoding="utf-8") as out:
            out.write(f"- {datetime.datetime.now():%H:%M:%S} {text}\n")


def ask(do, timeout=150, **values):
    """One command to the runner (Runner/Server.swift)."""
    with socket.create_connection(("127.0.0.1", PORT), timeout=timeout) as link:
        link.sendall(json.dumps({"do": do, **values}).encode() + b"\n")
        data = b""
        while part := link.recv(1 << 16):
            data += part
    reply = json.loads(data)
    if "error" in reply:
        fail(f"{do}: {reply['error']}")
    return reply


def items(everything=False):
    reply = ask("tree")
    found = []
    for item in reply["items"]:
        for key in ("label", "value", "placeholder"):  # no-break spaces read as spaces
            item[key] = item[key].replace("\u00a0", " ").replace("\u202f", " ")
        item["kind"] = TYPES.get(item["type"], str(item["type"]))
        text = item["label"] or item["value"] or item["placeholder"]
        seen = (item["w"] > 0 and item["h"] > 0 and item["x"] < reply["width"] and item["y"] < reply["height"]
                and item["x"] + item["w"] > 0 and item["y"] + item["h"] > 0)
        if everything or (seen and (text or item["kind"] in PRESSABLE) and item["kind"] not in ("application", "key")):
            found.append(item)
    return found


def line(number, item):
    flags = [name for name, on in (("disabled", not item["enabled"]), ("selected", item["selected"]),
                                   ("focused", item["focused"])) if on]
    value = f' ="{item["value"]}"' if item["value"] and item["value"] != item["label"] else ""
    hint = f' ({item["placeholder"]})' if item["placeholder"] else ""
    label = item["label"].replace("\n", " ⏎ ")
    return (f'#{number} {item["kind"]}{" *" if item["kind"] in PRESSABLE else ""} "{label}"{value}{hint}'
            f'{" {" + ", ".join(flags) + "}" if flags else ""} @{item["x"]:.0f},{item["y"]:.0f} {item["w"]:.0f}×{item["h"]:.0f}')


def matches(text, found, kind=None):
    low = text.lower()
    if kind:
        found = [i for i in found if i["kind"] == kind]
    names = lambda i: [i["label"].lower(), i["value"].lower(), i["placeholder"].lower()]
    hits = [i for i in found if low in names(i)] or [i for i in found if any(low in n for n in names(i))]
    return [i for i in hits if i["kind"] in PRESSABLE] or hits


def target(options):
    hits = matches(options.text, items(), options.kind)
    if len(hits) <= options.index:
        shoot("not-found")
        fail(f"«{options.text}» is not on the screen")
    return hits[options.index]


def center(item):
    return {"x": item["x"] + item["w"] / 2, "y": item["y"] + item["h"] / 2}


def shoot(name):
    now = state()
    path = pathlib.Path(now["run"]) / f"{datetime.datetime.now():%H%M%S}-{re.sub(r'[^A-Za-z0-9_-]+', '-', name)}.png"
    simctl("io", now["udid"], "screenshot", str(path))
    return path


def app_log():
    path = pathlib.Path(state()["run"]) / "app.log"
    return path.read_text(errors="replace").splitlines() if path.exists() else []


def health():
    """New crash reports and errors in the log since the last command."""
    now = state()
    crashes = [p.name for p in CRASHES.glob("Runner-*.ips") if p.stat().st_mtime > now["started"]]
    for name in crashes:
        if name not in now["crashes"]:
            print(f"CRASH {name}")
            record(f"CRASH {name}")
    lines = app_log()
    for text in lines[now["logged"]:]:
        if ERRORS.search(text):
            print(f"LOGERR {text[-300:]}")
            record(f"LOGERR {text[-300:]}")
    save(crashes=crashes, logged=len(lines))


def launch(now):
    simctl("launch", "--terminate-running-process", now["udid"], BUNDLE)


def background(command, log):
    return subprocess.Popen(command, stdout=open(log, "w"), stderr=subprocess.STDOUT, start_new_session=True).pid


def runner_products():
    """Builds the XCUITest runner once per change of its sources."""
    sources = HERE / "Runner"
    derived = ROOT / "runner"
    stamp = derived / "built"
    if not stamp.exists() or any(f.stat().st_mtime > stamp.stat().st_mtime for f in sources.iterdir() if f.is_file()):
        copy = ROOT / "runner-src"
        shutil.rmtree(copy, ignore_errors=True)
        shutil.copytree(sources, copy, ignore=shutil.ignore_patterns("*.xcodeproj"))
        sh("xcodegen", "generate", "--quiet", "--spec", str(copy / "project.yml"))
        sh("xcodebuild", "build-for-testing", "-quiet", "-project", str(copy / "KsimRunner.xcodeproj"), "-scheme",
           "KsimRunner", "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(derived), "ARCHS=arm64")
        stamp.touch()
    return next((derived / "Build/Products").glob("*.xctestrun"))


def own_devices():
    devices = json.loads(simctl("list", "-j", "devices", "available"))["devices"].values()
    return {d["name"]: d["udid"] for group in devices for d in group if d["name"].startswith("Kinolune QA ")}


def start(options):
    if STATE.exists():
        sys.exit("a run is open: ksim.py stop")
    booted = [d for group in json.loads(simctl("list", "-j", "devices", "booted"))["devices"].values() for d in group]
    if booted:
        sys.exit(f"a simulator already runs ({booted[0]['name']}): one at a time")
    products = runner_products()
    folder = ROOT / "runs" / f"{datetime.datetime.now():%Y%m%d-%H%M%S}-{options.device}"
    folder.mkdir(parents=True)
    # A device of its own: nothing of the owner's simulators is touched. It
    # stays for the next run, a first boot takes minutes.
    model = options.model or MODELS[options.device]
    udid = own_devices().get(f"Kinolune QA {model}") or simctl("create", f"Kinolune QA {model}", model).strip()
    save(udid=udid, run=str(folder), started=time.time(), crashes=[], logged=0, app=str(options.app))
    simctl("boot", udid)
    simctl("bootstatus", udid, "-b")
    # The typing tips of a fresh device cover the screen.
    simctl("spawn", udid, "defaults", "write", "com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction", "-bool", "YES")
    for key in ("keyboard", "keyboard-audio", "lock-unlock"):
        simctl("spawn", udid, "defaults", "write", "com.apple.preferences.sounds", key, "-bool", "NO")
    language = options.language
    simctl("spawn", udid, "defaults", "write", "-g", "AppleLanguages", "-array", language)
    simctl("spawn", udid, "defaults", "write", "-g", "AppleLocale", "-string", options.locale)
    simctl("uninstall", udid, BUNDLE, check=False)
    simctl("install", udid, str(options.app))
    if options.media:
        documents = pathlib.Path(simctl("get_app_container", udid, BUNDLE, "data").strip()) / "Documents"
        shutil.copytree(options.media, documents, dirs_exist_ok=True)
    log = background(["xcrun", "simctl", "spawn", udid, "log", "stream", "--style", "compact", "--predicate",
                      'process == "Runner" AND (eventMessage CONTAINS "flutter:" OR messageType == fault)'],
                     folder / "app.log")
    launch(state())
    environment = {**os.environ, "TEST_RUNNER_KSIM_PORT": str(PORT)}
    runner = subprocess.Popen(["xcodebuild", "test-without-building", "-xctestrun", str(products), "-destination",
                               f"id={udid}", "-resultBundlePath", str(folder / "runner.xcresult")],
                              stdout=open(folder / "runner.log", "w"), stderr=subprocess.STDOUT, env=environment,
                              start_new_session=True).pid
    save(pids=[log, runner])
    # The first boot of a new simulator keeps a small Mac busy for minutes.
    end = time.time() + 300
    while time.time() < end:
        try:
            ask("ping", timeout=5, bundle=BUNDLE)
            break
        except (OSError, ValueError):
            time.sleep(1)
    else:
        sys.exit(f"the runner did not start: {folder}/runner.log")
    launch(state())
    record(f"start {options.device}")
    print(f"run {folder}")


def stop(options):
    if options.delete:
        for udid in own_devices().values():
            simctl("shutdown", udid, check=False)
            simctl("delete", udid)
        if not STATE.exists():
            return
    now = state()
    health()
    now = state()
    try:
        ask("stop", timeout=5)
    except (OSError, ValueError, SystemExit):
        pass
    for pid in now.get("pids", []):
        try:
            os.killpg(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    simctl("shutdown", now["udid"], check=False)
    folder = pathlib.Path(now["run"])
    shutil.rmtree(folder / "runner.xcresult", ignore_errors=True)
    errors = [text for text in (folder / "app.log").read_text(errors="replace").splitlines() if ERRORS.search(text)]
    notes = (folder / "notes.md").read_text() if (folder / "notes.md").exists() else "Находок нет.\n"
    (folder / "report.md").write_text(
        f"# {folder.name}\n\nСбоев: {len(now['crashes'])}. Ошибок в журнале: {len(errors)}.\n\n{notes}", encoding="utf-8")
    STATE.unlink()
    print(f"report {folder}/report.md")


def wait(options):
    end = time.time() + options.timeout
    while time.time() < end:
        if bool(matches(options.text, items())) != options.gone:
            return
        time.sleep(0.5)
    shoot("wait")
    fail(f"«{options.text}» {'is still there' if options.gone else 'did not appear'} in {options.timeout:.0f} s")


def swipe(options):
    size = ask("tree")
    width, height = size["width"], size["height"]
    x = y = None
    if options.at:
        place = center(matches(options.at, items())[0])
        x, y = place["x"], place["y"]
    x, y = x or width / 2, y or height / 2
    ends = {"up": (x, height * 0.72, x, height * 0.28), "down": (x, height * 0.28, x, height * 0.72),
            "left": (width * 0.8, y, width * 0.2, y), "right": (width * 0.2, y, width * 0.8, y)}
    x1, y1, x2, y2 = ends[options.to]
    for _ in range(options.times):
        ask("drag", x=x1, y=y1, x2=x2, y2=y2)


def erase(_):
    now = state()
    udid = now["udid"]
    simctl("uninstall", udid, BUNDLE)
    simctl("install", udid, now["app"])
    launch(now)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)

    def add(name, action, help, text=False, act=True):
        sub = commands.add_parser(name, help=help)
        sub.set_defaults(action=action, act=act)
        if text:
            sub.add_argument("text")
            sub.add_argument("--index", type=int, default=0)
            sub.add_argument("--kind")
        return sub

    sub = add("start", start, "a new run on a new simulator", act=False)
    sub.add_argument("--app", type=pathlib.Path, required=True, help="Runner.app built for the simulator")
    sub.add_argument("--device", choices=MODELS, default="iphone")
    sub.add_argument("--model", help="another device type of simctl")
    sub.add_argument("--media", type=pathlib.Path, help="folder to put into «Files» of the app")
    sub.add_argument("--language", default="ru")
    sub.add_argument("--locale", default="ru_RU")
    sub = add("stop", stop, "write report.md, turn the simulator off", act=False)
    sub.add_argument("--delete", action="store_true", help="delete the simulators of this tool too")
    add("restart", lambda _: launch(state()), "start the app again")
    add("erase", erase, "install the app anew")
    sub = add("tree", lambda o: print("\n".join(line(n, i) for n, i in enumerate(items(o.all)))), "the screen")
    sub.add_argument("--all", action="store_true")
    sub = add("texts", lambda o: print("\n".join(i["label"] or i["value"] for i in items() if i["label"] or i["value"])),
              "what a person can read")
    add("find", lambda o: print("\n".join(line(n, i) for n, i in enumerate(matches(o.text, items(), o.kind)))),
        "elements with a text", text=True)
    add("tap", lambda o: ask("tap", **center(target(o))), "touch an element", text=True)
    add("hold", lambda o: ask("hold", **center(target(o))), "a long press", text=True)
    sub = add("tapxy", lambda o: ask("tap", x=o.x, y=o.y), "touch a point")
    sub.add_argument("x", type=float)
    sub.add_argument("y", type=float)
    sub = add("type", lambda o: ask("type", text=o.text.replace("\\n", "\n")), "type into the field with the keyboard")
    sub.add_argument("text")
    sub = add("swipe", swipe, "scroll or turn a page")
    sub.add_argument("to", choices=["up", "down", "left", "right"])
    sub.add_argument("times", type=int, nargs="?", default=1)
    sub.add_argument("--at", help="on the element with this text")
    add("back", lambda _: ask("drag", x=2, y=400, x2=320, y2=400), "the edge swipe back")
    add("home", lambda _: ask("home"), "to the Home Screen")
    sub = add("rotate", lambda o: ask("rotate", to=o.to), "turn the device")
    sub.add_argument("to", choices=["portrait", "left", "right", "down"])
    sub = add("open", lambda o: simctl("openurl", state()["udid"], o.url), "open a link")
    sub.add_argument("url")
    sub = add("wait", wait, "wait for a text", text=True)
    sub.add_argument("--timeout", type=float, default=15)
    sub.add_argument("--gone", action="store_true")
    sub = add("shot", lambda o: print(shoot(o.name)), "a picture of the screen")
    sub.add_argument("name", nargs="?", default="shot")
    sub = add("logs", lambda o: print("\n".join(app_log()[-o.tail:])), "the log of the app")
    sub.add_argument("--tail", type=int, default=40)

    def note(options):
        with open(pathlib.Path(state()["run"]) / "notes.md", "a", encoding="utf-8") as out:
            out.write(f"## {options.level} {options.title}\n\n{options.details}\n\n{shoot('note').name}\n\n")

    sub = add("note", note, "a finding, with a picture")
    sub.add_argument("level", choices=["P0", "P1", "P2", "P3"])
    sub.add_argument("title")
    sub.add_argument("--details", default="")

    options = parser.parse_args()
    options.action(options)
    if options.act:
        record(" ".join(sys.argv[1:]))
        time.sleep(0.4)
        health()


if __name__ == "__main__":
    main()
