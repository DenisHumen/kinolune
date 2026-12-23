# SPDX-License-Identifier: MPL-2.0
"""Steps of screen-container.sh, see there. Runs as root in the container."""

import os
import pty
import subprocess
import sys
import termios
import time

from term import Failed, Terminal

CONSOLE, LOGIN = "kinolune-console@tty1.service", "kinolune-login@tty1.service"
PROGRAM = "/usr/bin/kinolune-console"


class Screen(Terminal):
    """The other end of /dev/tty1: programs come and go on it."""

    def __init__(self):  # noqa: the program is not started here
        self.cols, self.rows, self.raw, self.rest, self.alt, self.code = 80, 24, b"", b"", False, None
        self.clear()
        self.fd, slave = pty.openpty()
        termios.tcsetwinsize(slave, (24, 80))
        path = os.ttyname(slave)
        os.close(slave)
        os.set_blocking(self.fd, False)
        for p in ("/dev/tty1", "/dev/tty0", "/dev/console"):
            if os.path.lexists(p):
                os.unlink(p)
        os.symlink(path, "/dev/tty1")
        os.symlink("/dev/tty1", "/dev/console")  # of the rescue shell
        os.symlink("/dev/null", "/dev/tty0")

    def feed(self, text):
        # agetty and bash clear the screen in their own ways.
        for seq in ("\x1b[3J", "\x1bc"):
            text = text.replace(seq, "\x1b[H\x1b[2J" if seq == "\x1bc" else "")
        super().feed(text)


def ctl(*args, check=True):
    r = subprocess.run(["systemctl", *args], capture_output=True, text=True)
    if check and r.returncode:
        raise Failed(f"systemctl {args}: {r.stderr}")
    return r.stdout.strip()


def active(unit, want=True, timeout=20):
    end = time.monotonic() + timeout
    while (ctl("is-active", unit, check=False) == "active") != want:
        if time.monotonic() > end:
            raise Failed(f"{unit} is {ctl('is-active', unit, check=False)}\n" + subprocess.run(
                ["journalctl", "-b", "--no-pager", "-n", "40"], capture_output=True, text=True).stdout)
        time.sleep(0.3)


def log_in(t):
    t.wait("login:")
    t.key("anna", "enter")
    t.wait("Password:")
    t.key("Screen-pass-1", "enter")
    t.wait("]$")


def management(t):
    active(CONSOLE)
    t.wait("Server management", "F3 command line", timeout=40)


def main():
    t = Screen()
    for u in ("getty@tty1.service", "kmsconvt@tty1.service", "autovt@tty1.service"):
        ctl("stop", u, check=False)

    # The preset turns it on; then the usual log-in of tty1 does not start.
    ctl("preset", CONSOLE)
    if ctl("is-enabled", CONSOLE) != "enabled":
        raise Failed("the preset does not enable the screen")
    for u in ("getty@tty1.service", "autovt@tty1.service"):
        ctl("start", u, check=False)
        active(u, False)
    ctl("start", CONSOLE)
    management(t)
    print("OK the management instead of the log-in", flush=True)

    t.key("f3")
    t.wait("Log in to use the command line", "login:", gone=["Server management"])
    active(LOGIN)
    active(CONSOLE, False)
    log_in(t)
    if "To manage the server, type menu" not in t.screen():
        raise Failed("no line about the menu after the log-in:\n" + t.screen())
    t.key("menu", "enter")
    t.wait("Server management", "Ctrl+C quit")
    t.key("ctrl-c")
    t.wait("]$", gone=["Server management"])
    t.key("exit", "enter")
    management(t)
    print("OK command line, log-in, menu, back to the shell, log out, the management again", flush=True)

    # Often and quickly: the limit of a broken program does not count this.
    for _ in range(6):
        t.key("f3")
        log_in(t)
        t.key("exit", "enter")
        management(t)
    print("OK six times in a row", flush=True)

    # A program that does not start.
    os.rename(PROGRAM, PROGRAM + ".good")
    with open(PROGRAM, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexit 1\n")
    os.chmod(PROGRAM, 0o755)
    ctl("kill", "-s", "KILL", CONSOLE)
    t.wait("The management screen does not start", "login:", timeout=60)
    log_in(t)
    t.key("exit", "enter")  # still broken: the log-in comes back, not a dead screen
    t.wait("]$", timeout=5)
    active(LOGIN, timeout=60)
    t.clear()
    t.wait("The management screen does not start", "login:", timeout=60)
    os.replace(PROGRAM + ".good", PROGRAM)
    log_in(t)
    t.key("exit", "enter")
    management(t)
    print("OK a broken program leads to the log-in, a repaired one comes back", flush=True)

    # A stopped alpha-admin.
    ctl("stop", "alpha-admin.service")
    t.wait("Server management does not answer", "F3 command line", timeout=40)
    t.wait("The management service does not answer", "login:", timeout=130)
    log_in(t)
    ctl("start", "alpha-admin.service")
    t.key("exit", "enter")
    management(t)
    print("OK without alpha-admin the log-in appears", flush=True)

    # A stop is a stop: nothing comes up by itself.
    for u, other in ((CONSOLE, LOGIN), (LOGIN, CONSOLE)):
        ctl("start", u)
        active(u)
        time.sleep(2)
        ctl("stop", u)
        time.sleep(3)
        active(other, False)
    print("OK a stopped unit does not bring the other", flush=True)

    # The rescue mode takes the screen and keeps it.
    for u in (CONSOLE, LOGIN):
        ctl("start", u)
        active(u)
        time.sleep(2)
        ctl("start", "rescue.service")
        time.sleep(4)
        for x in (CONSOLE, LOGIN):
            active(x, False)
        if ctl("is-active", "rescue.service", check=False) != "active":
            raise Failed("the rescue shell does not stay")
        ctl("stop", "rescue.service")
    print("OK the rescue mode", flush=True)

    # Turned off by the administrator, also while the log-in is there.
    ctl("start", LOGIN)
    active(LOGIN)
    t.clear()
    log_in(t)
    ctl("disable", CONSOLE)
    t.key("exit", "enter")
    time.sleep(4)
    active(CONSOLE, False)
    if "ConditionResult=yes" not in ctl("show", "-p", "ConditionResult", "getty@tty1.service", "kmsconvt@tty1.service"):
        raise Failed("no usual log-in after the management was turned off")
    for how in (["enable", CONSOLE], ["mask", CONSOLE]):
        ctl(*how)
    ctl("stop", "getty@tty1.service", "kmsconvt@tty1.service", check=False)
    ctl("start", "getty@tty1.service")
    active("getty@tty1.service")
    print("OK disabled or masked: the usual log-in of tty1", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Failed as e:
        sys.exit(f"FAILED: {e}")
