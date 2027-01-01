# SPDX-License-Identifier: MPL-2.0
"""What apps_check.py and apps_known.py share: asking the apps helper as the web daemon does."""
import json
import os
import socket
import subprocess
import time
import urllib.request

APPS = "/var/lib/alpha/apps"
POOLS = "/var/srv/pools"


def ask(op, **args):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(120)
    s.connect("/run/alpha-admin/apps.sock")
    s.sendall(json.dumps({"op": op, "actor": "anna", **args}).encode() + b"\n")
    data = b""
    while chunk := s.recv(65536):
        data += chunk
        if data.endswith(b"\n"):
            break
    return json.loads(data)


def sh(cmd, check=True):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and r.returncode:
        raise SystemExit(f"{cmd}: {r.returncode}\n{r.stdout}{r.stderr}")
    return r.stdout.strip()


def ok(what, good, more=""):
    if not good:
        print(f"FAILED: {what}\n{more}", flush=True)
        print(sh("systemctl --failed --no-legend; journalctl -n 400 --no-pager -o cat | grep -v 'pids.max\\|BTRFS\\|alpha-admin-apps@' | tail -45", check=False))
        raise SystemExit(1)
    print(f"ok: {what}", flush=True)


def app(ident):
    for a in ask("apps")["apps"]["apps"]:
        if a["id"] == ident:
            return a
    return None


def settled(ident, seconds=600):
    """Wait until the job of the app is over."""
    end = time.time() + seconds
    while time.time() < end:
        a = app(ident)
        if a is None or not a.get("phase"):
            return a
        time.sleep(1)
    raise SystemExit(f"{ident}: the job does not end\n{a}\n" + sh("journalctl -n 80 --no-pager -o cat", check=False))


def get(port, path="/", seconds=60):
    for _ in range(seconds):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=5) as r:
                return r.read().decode(errors="replace")
        except OSError as e:
            last = e
            time.sleep(1)
    return f"no answer: {last}"


def inside(unit, cmd, check=True):
    return sh(f"podman exec {unit} sh -c '{cmd}'", check)
