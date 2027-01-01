#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""A made-up UPS on a pseudo terminal and what the server does (inside ups-container.sh)."""

import json
import os
import pty
import subprocess
import sys
import threading
import time
import tty

RUN = "/run/kinolune-ups"
PRIV = "/usr/libexec/alpha/alpha-admin-priv"


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    sys.exit(1)


class Ups:
    """Megatec: what cheap line-interactive UPSes speak."""

    def __init__(self, link):
        self.master, slave = pty.openpty()
        tty.setraw(slave)
        os.chmod(os.ttyname(slave), 0o666)
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink(os.ttyname(slave), link)
        self.volts, self.dark, self.low, self.mute, self.said = 13.6, False, False, False, []
        threading.Thread(target=self.talk, daemon=True).start()

    def talk(self):
        buf = b""
        while True:
            buf += os.read(self.master, 100)
            while b"\r" in buf:
                cmd, buf = buf.split(b"\r", 1)
                cmd = cmd.decode("ascii", "replace")
                if cmd not in ("Q1", "F", "I"):
                    self.said.append(cmd)
                if self.mute:
                    continue
                answer = {
                    "Q1": f"({0 if self.dark else 230:05.1f} 230.0 230.0 017 50.0 {self.volts:04.1f} 25.0 {self.dark:d}{self.low:d}001001",
                    "F": "#230.0 004 12.00 50.0",
                    "I": f"#{'KINOLUNE':15} {'LAB950':10} {'V1.0':10}",
                }.get(cmd)
                if answer:
                    os.write(self.master, answer.encode() + b"\r")


def status():
    try:
        with open(f"{RUN}/status.json", encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def notices():
    try:
        with open("/var/lib/alpha/notify/notices.json", encoding="utf-8") as f:
            return {n["code"]: n for n in json.load(f)}
    except FileNotFoundError:
        return {}


def wait(what, check, seconds=40):
    end = time.time() + seconds
    while time.time() < end:
        if check():
            return
        time.sleep(0.5)
    fail(f"{what}: {status()} {list(notices())}")


def offs():
    try:
        with open("/lab/systemctl.log", encoding="utf-8") as f:
            return f.read().count("poweroff -i")
    except FileNotFoundError:
        return 0


def start():
    subprocess.run(["install", "-d", "-o", "nut", "-g", "nut", "-m", "0770", f"{RUN}/state"], check=True)
    return subprocess.Popen([PRIV, "ups"], env={**os.environ, "PATH": "/lab/bin:" + os.environ["PATH"]})


def main():
    rootfs = sys.argv[1]
    os.makedirs("/lab/bin", exist_ok=True)
    with open("/lab/bin/systemctl", "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\necho "$*" >> /lab/systemctl.log\n')
    os.chmod("/lab/bin/systemctl", 0o755)
    os.makedirs("/var/lib/alpha", exist_ok=True)

    p = start()
    if p.wait(60) != 0 or status():
        fail("without a UPS the service does not end in peace")
    ok("no UPS: the service ends, there is nothing to show")

    ups = Ups("/lab/ups")
    os.makedirs("/etc/kinolune", exist_ok=True)
    with open("/etc/kinolune/ups.conf", "w", encoding="utf-8") as f:
        f.write("# made up\n[lab]\n\tdriver = nutdrv_qx\n\tport = /lab/ups\n\tprotocol = megatec\n\tpollinterval = 1\n"
                "\tdefault.battery.voltage.high = 13.6\n\tdefault.battery.voltage.low = 10.4\n")
    p = start()
    wait("the UPS is not seen", lambda: status().get("state") == "online")
    st = status()
    if "LAB95" not in st["model"] or st.get("load") != 17 or st.get("charge", 0) < 95 or "runtime" in st:
        fail(f"{st}")
    ok(f"the driver of NUT talks to the UPS: {st['model']}, charge {st['charge']} %, load {st['load']} %")

    ups.dark, ups.volts = True, 13.0
    wait("no news of the cut", lambda: "ups_on_battery" in notices())
    if offs():
        fail("turned off too early")
    ups.dark = False
    wait("no news of the light", lambda: "ups_power_back" in notices() and "ups_on_battery" not in notices())
    if status()["state"] != "online" or offs():
        fail(f"{status()} {offs()}")
    ok("a short cut: a notice, the server works on, the notice leaves with the light")

    ups.mute = True
    wait("silence is not told", lambda: "ups_lost" in notices(), 120)
    ups.mute = False
    wait("the UPS is not back", lambda: "ups_lost" not in notices() and status()["state"] == "online", 120)
    ok("a pulled cable is told and forgiven; nothing is turned off")

    ups.dark, ups.volts = True, 11.0
    wait("the server is not turned off", lambda: offs() == 1)
    if "ups_shutdown" not in notices() or status()["state"] != "low":
        fail(f"{status()} {list(notices())}")
    p.terminate()
    if p.wait(20):
        fail("the service does not stop")
    hook = f"{rootfs}/usr/lib/systemd/system-shutdown/kinolune-ups"
    subprocess.run(["bash", hook, "reboot"], check=True)
    if any(x.startswith("S") for x in ups.said):
        fail(f"a restart cut the power: {ups.said}")
    subprocess.run(["bash", hook, "poweroff"], check=False)
    if not any(x.startswith("S") and "R" in x for x in ups.said):
        fail(f"the UPS was not told to cut the load and come back: {ups.said}")
    ok(f"the battery runs low: the server is turned off once, then the UPS, with a start when the light is back ({ups.said[-1]})")

    ups.dark, ups.volts = False, 13.6
    p = start()
    wait("after the cut", lambda: status().get("state") == "online")
    if os.path.exists(f"{RUN}/killpower") or "ups_shutdown" not in notices():
        fail("the next start")
    p.terminate()
    ok("the next start: all is well, and the page says why the server was off")


main()
