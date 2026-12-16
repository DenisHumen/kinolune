#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""SUB-012 live: two instances of the real Linux app against the test backend.

    tools/qa/cloud/app.py --stand <stand.sh of the backend> [--out DIR]

Builds integration_test/cloud_account_live_test.dart as a profile app with
the stand's address, then runs it twice, each in its own container under its
own headless Wayland desktop. The two share a «home» network while one joins
the other's family; then that network goes away and only the backend is left
(through a forwarder, so that each sees it at 127.0.0.1). Screenshots and
logs go to --out.

Needs Docker, Flutter and the image of `tools/qa/e2e/run.sh --wayland`
(pa-test-e2e-runner-wl:1). Only this run's containers and network are made
and removed.
"""

import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

import e2e

ROOT = e2e.ROOT
APP = e2e.APP
IMAGE = "pa-test-e2e-runner-wl:1"
NET = "pa-test-cloud-home"
ROLES = ("phone", "tv")

# In the container: 127.0.0.1:<port> → the socket the script listens on.
FORWARD = """
import socket, sys, threading
def pump(a, b):
    try:
        while d := a.recv(65536): b.sendall(d)
    except OSError: pass
    finally:
        for s in (a, b):
            try: s.shutdown(socket.SHUT_RDWR)
            except OSError: pass
l = socket.create_server(("127.0.0.1", int(sys.argv[1])))
while True:
    c, _ = l.accept()
    u = socket.socket(socket.AF_UNIX); u.connect(sys.argv[2])
    for p in ((c, u), (u, c)): threading.Thread(target=pump, args=p, daemon=True).start()
"""

RUN = r"""
export XDG_RUNTIME_DIR=/tmp/run && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
python3 -c "$PA_FORWARD" "$PA_PORT" /work/backend.sock &
# The size the window opens with: a resize during its first frame may leave
# it without frames for good under headless sway.
printf 'output HEADLESS-1 resolution 1280x800 position 0 0\ndefault_border none\n' >/tmp/sway.conf
WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
unset DISPLAY
# A session bus, as every desktop has one (notifications ask for it).
exec dbus-run-session -- /work/bundle/kinolune
"""


def pump(a: socket.socket, b: socket.socket) -> None:
    try:
        while data := a.recv(65536):
            b.sendall(data)
    except OSError:
        pass
    finally:
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def serve(path: Path, port: int) -> None:
    """The backend's loopback port as a Unix socket for the containers."""
    path.unlink(missing_ok=True)
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(str(path))
    listener.listen(64)

    def loop():
        while True:
            c, _ = listener.accept()
            up = socket.create_connection(("127.0.0.1", port))
            for pair in ((c, up), (up, c)):
                threading.Thread(target=pump, args=pair, daemon=True).start()

    threading.Thread(target=loop, daemon=True).start()


def docker(*args: str, check: bool = True) -> str:
    return subprocess.run(["docker", *args], check=check, capture_output=True, text=True).stdout


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--stand", required=True)
    p.add_argument("--port", type=int, default=8660)
    p.add_argument("--out", default=str(ROOT / "build/cloud-app"))
    p.add_argument("--no-build", action="store_true", help="use the bundle of the last run")
    a = p.parse_args()
    out = Path(a.out).resolve()
    work = out / "work"
    bundle = out / "bundle"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    for old in [*out.glob("*.png"), *out.glob("*.log")]:
        old.unlink()
    if not a.no_build:
        build = (
            "export PATH=$HOME/opt/flutter/bin:$HOME/.cargo/bin:$PATH; flutter pub get >/dev/null;"
            " exec nice flutter build linux --profile -t integration_test/cloud_account_live_test.dart"
            f" --dart-define=KINOLUNE_ACCOUNT_URL=http://127.0.0.1:{a.port} --dart-define=KINOLUNE_FLAVOR=full"
        )
        home = os.environ["HOME"]
        subprocess.run(
            ["docker", "run", "--rm", "--name", "pa-test-cloud-build", "-u", f"{os.getuid()}:{os.getgid()}",
             "-e", f"HOME={home}", "-v", f"{home}:{home}", "-w", str(APP), "-e", "CARGO_KINOLUNE_FLAVOR=full",
             "-e", f"CARGO_TARGET_DIR={os.environ.get('CARGO_TARGET_DIR', ROOT / 'target')}",
             "-e", "CARGO_BUILD_JOBS", IMAGE, "bash", "-c", build],
            check=True,
        )
        shutil.rmtree(bundle, ignore_errors=True)
        shutil.copytree(APP / "build/linux/x64/profile/bundle", bundle, symlinks=True)
    shutil.copytree(bundle, work / "bundle", symlinks=True)
    serve(work / "backend.sock", a.port)

    def stand(*args: str) -> str:
        return subprocess.run([a.stand, *args], check=True, capture_output=True, text=True).stdout.strip()

    (work / "gift").write_text(stand("gift", "1"))
    login = f"app-{int(time.time())}"
    names = {r: f"pa-test-cloud-{r}" for r in ROLES}

    def clean():
        docker("rm", "-f", *names.values(), check=False)
        docker("network", "rm", NET, check=False)

    clean()
    docker("network", "create", NET)
    logs, runs, tries = {}, {}, {}

    def start(role: str) -> None:
        docker("rm", "-f", names[role], check=False)
        shutil.rmtree(work / f"data-{role}", ignore_errors=True)
        (work / f"data-{role}").mkdir()
        logs[role] = open(out / f"{role}.log", "w")
        tries[role] = tries.get(role, 0) + 1, time.time()
        data = f"/work/data-{role}"
        runs[role] = subprocess.Popen(
            ["docker", "run", "--rm", "--name", names[role], "--hostname", f"kinolune-{role}", "--network", NET,
             "-u", f"{os.getuid()}:{os.getgid()}", "-v", f"{work}:/work", "--cpus", "6",
             "-e", "LANG=ru_RU.UTF-8", "-e", "LC_ALL=ru_RU.UTF-8", "-e", f"HOME={data}",
             "-e", f"XDG_DATA_HOME={data}/data", "-e", f"XDG_CONFIG_HOME={data}/config",
             "-e", f"XDG_CACHE_HOME={data}/cache", "-e", f"PA_CLOUD_ROLE={role}", "-e", "PA_CLOUD_OUT=/work",
             "-e", f"PA_PORT={a.port}", "-e", f"PA_FORWARD={FORWARD}", IMAGE, "bash", "-c", RUN],
            stdout=logs[role], stderr=subprocess.STDOUT,
        )

    try:
        for role in ROLES:
            start(role)
        signed, apart, end = set(), False, time.time() + 720
        results: dict[str, bool] = {}
        while len(results) < len(ROLES) and time.time() < end:
            time.sleep(0.3)
            for role in ROLES:
                page = work / f"signin-{role}"
                if role not in signed and page.exists():
                    signed.add(role)
                    j = json.loads(page.read_text())
                    e2e.browser_sign_in(j["url"], j["code"], login)
                text = (out / f"{role}.log").read_text(errors="replace")
                # The test framework waits for a first frame that headless
                # sway sometimes never asks for; the app has not started yet.
                count, since = tries[role]
                if "OK app started" not in text and time.time() - since > 45 and count < 4:
                    print(f"{role}: no first frame, started again")
                    start(role)
                    continue
                if role not in results:
                    if "All tests passed" in text:
                        results[role] = True
                    elif "Some tests failed" in text or runs[role].poll() is not None:
                        results[role] = False
            if not apart and all((work / f"ready-{r}").exists() for r in ROLES):
                for name in names.values():
                    docker("network", "disconnect", NET, name)
                apart = True
                (work / "apart").write_text("1")
    finally:
        clean()
        for log in logs.values():
            log.close()
    for shot in work.glob("*.png"):
        shutil.copy(shot, out / shot.name)
    for role in ROLES:
        for line in (out / f"{role}.log").read_text(errors="replace").splitlines():
            if line.startswith("CLOUD ") or "timed out" in line:
                print(line)
        print(f"{role}: {'passed' if results.get(role) else 'FAILED'}")
    shutil.rmtree(work, ignore_errors=True)
    return 0 if len(results) == len(ROLES) and all(results.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
