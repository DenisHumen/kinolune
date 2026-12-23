# SPDX-License-Identifier: MPL-2.0
"""Steps of vm-console-e2e.sh, see there.

    vm_console_e2e.py STEP [ARG] -- COMMAND...

COMMAND starts kinolune-console over SSH; for tty1 it runs a command in the VM.
"""

import os
import socket
import subprocess
import sys
import time

from term import Failed, Terminal

PASSWORD = os.environ["E2E_PASSWORD"]


def log_in(command, cols=80, rows=24):
    t = Terminal(command, cols, rows, {"TERM": "xterm-256color"})
    t.wait("Password", timeout=60)
    t.type(PASSWORD)
    t.key("enter")
    t.wait("Summary", "Power", gone=["Password"])
    return t


def leave(t):
    t.key("ctrl-c")
    t.wait("> Cancel")
    t.key("down", "enter")
    if t.end() != 0 or PASSWORD.encode() in t.raw:
        raise Failed("the exit code or the password on the screen")


def pool(command):
    t = log_in(command)
    t.key("2", "enter")
    t.focus("Create pool")
    t.key("enter")
    t.wait("1 of 3")
    for disk in ("vdb", "vdc"):
        t.focus(disk)
        t.key("space")
    t.focus("Next")
    t.key("enter")
    t.wait("2 of 3")
    t.focus("Mirror")
    t.key("space")
    t.focus("Next")
    t.key("enter")
    t.wait("3 of 3", "vdb", "vdc")
    t.focus("Pool name")
    t.type("console")
    t.focus("Disk names")
    t.type("vdb vdc")
    t.focus("Your password")
    t.type(PASSWORD)
    t.focus("Erase")
    t.key("enter")
    # The page of the running task has the same title, not the layout.
    t.wait("/ console", "Mirror (btrfs raid1)", gone=["3 of 3"], timeout=180)
    leave(t)


def opening(command, want):
    t = log_in(command)
    t.key("5", "enter")
    t.focus("Media server")
    t.key("space")
    t.wait("[x] Media server" if want == "on" else "[ ] Media server")
    leave(t)


def address(command, end, addr, prefix, gateway, dns=""):
    """Tries a new address of the active network over this very connection.

    keep: confirms it here; wait: watches the old settings come back; leave:
    goes away as soon as the trial runs (the connection may break)."""
    t = log_in(command)
    t.key("5", "enter")
    t.focus("● ")
    # The active network, not a port: only what can be opened is chosen.
    t.key("enter")
    t.focus("Change address")
    t.key("enter")
    t.wait("Server address", "IPv4")
    if "< Manual >" not in t.screen():
        t.key("up", "up", "up", "space")
        t.wait("< Manual >")
    for label, value in (("Address ", addr), ("Prefix ", prefix), ("Gateway ", gateway), ("DNS servers", dns or gateway)):
        t.focus(label)
        t.key("\x15")
        t.type(value)
    t.focus("Next")
    t.key("enter")
    t.wait("Try the new settings?", addr, "> Cancel")
    t.key("down", "enter")
    t.wait("New address", "s left")
    if end == "leave":
        t.settle(3)
        return
    t.wait("New address: " + addr, "Keep the new address")
    if end == "wait":
        t.wait("The previous settings are back", timeout=90)
    else:
        t.focus("Keep the new address")
        t.key("enter")
        t.wait("The new address is saved", addr)
    leave(t)


def journal(command):
    t = log_in(command, 200, 60)
    t.key("8", "enter")
    t.focus("Media server")
    t.key("enter")
    s = t.wait("Log / Media server", gone=["Loading"])
    if not any(":" in r[60:72] for r in s.split("\n")[4:]):
        raise Failed("no lines in the journal:\n" + s)
    leave(t)


def restart(t, version):
    t.wait("> Cancel", version)
    t.key("down", "enter")
    t.settle(5)  # the restart ends the connection, the script waits for it


def update(command, version):
    t = log_in(command)
    t.key("6", "enter")
    t.focus("Check for updates")
    t.key("enter")
    t.wait(version, timeout=180)
    t.focus("Install now")
    t.key("enter")
    restart(t, version)


def rollback(command, version):
    t = log_in(command)
    t.key("6", "enter")
    t.focus("Roll back to")
    t.key("enter")
    restart(t, version)


SENDKEY = {"-": "minus", " ": "spc", "\n": "ret"}


def tty1(command, monitor):
    def text():
        return subprocess.run([*command, "iconv -f UTF-32LE -t UTF-8 /dev/vcsu1"], capture_output=True,
                              encoding="utf-8", check=True).stdout

    def wait(*want):
        end = time.monotonic() + 60
        while time.monotonic() < end:
            s = text()
            if all(w in s for w in want):
                return s
            time.sleep(1)
        raise Failed(f"no {want!r} on tty1:\n{s}")

    def type_keys(s):
        with socket.socket(socket.AF_UNIX) as m:
            m.connect(monitor)
            for c in s:
                key = SENDKEY.get(c) or (f"shift-{c.lower()}" if c.isupper() else c)
                m.sendall(f"sendkey {key}\n".encode())
                time.sleep(0.15)
            time.sleep(0.5)

    wait("Password")
    type_keys("anna\n" + PASSWORD)
    if PASSWORD in text():
        raise Failed("the password is on tty1")
    type_keys("\n")
    wait("Summary", "Power")
    type_keys("4")
    if "•" not in wait("Media server"):
        raise Failed("no signs of the font of the screen")
    # The kernel must not write over the screen: an error and what the log-ins
    # over SSH leave in the audit log meanwhile.
    subprocess.run([*command, "echo '<3>kinolune e2e' > /dev/kmsg"], check=True)
    time.sleep(3)
    s = text()
    if "kinolune e2e" in s or "audit:" in s or "Media server" not in s:
        raise Failed("kernel messages on tty1:\n" + s)


if __name__ == "__main__":
    split = sys.argv.index("--")
    step, args = sys.argv[1], sys.argv[2:split]
    try:
        {"pool": pool, "opening": opening, "journal": journal, "address": address, "update": update, "rollback": rollback,
         "tty1": tty1}[step](sys.argv[split + 1:], *args)
    except Failed as e:
        sys.exit(f"FAILED {step}: {e}")
