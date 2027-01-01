# SPDX-License-Identifier: MPL-2.0
"""Steps of vm-console-e2e.sh, see there.

    vm_console_e2e.py STEP [ARG] -- COMMAND...

COMMAND starts kinolune-console over SSH; for tty1 it runs a command in the VM
(tty1 MONITOR SHOTS screen|broken|address ADDR keep|wait|start|silent).
"""

import os
import socket
import struct
import subprocess
import sys
import time
import zlib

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


def keep(command):
    """Logs in while a trial runs: the question is there at once."""
    t = Terminal(command, 80, 24, {"TERM": "xterm-256color"})
    t.wait("Password", timeout=30)
    t.type(PASSWORD)
    t.key("enter")
    t.wait("New address: ", "> Keep the new address")
    t.key("enter")
    t.wait("The new address is saved")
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


SENDKEY = {"-": "minus", " ": "spc", "\n": "ret", ".": "dot", "/": "slash", ",": "comma", "@": "shift-2"}
UNIT = "kinolune-console@tty1.service"


class Tty1:
    """The screen of the VM: keys from the QEMU monitor, the text from
    /dev/vcsu1, pictures from QEMU. `command` runs a shell command in the VM."""

    def __init__(self, command, monitor, shots):
        self.command, self.monitor, self.shots = command, monitor, shots
        os.makedirs(shots, exist_ok=True)

    def vm(self, cmd, check=True):
        return subprocess.run([*self.command, cmd], capture_output=True, encoding="utf-8", check=check).stdout

    def text(self):
        s = self.vm("stty size -F /dev/tty1; iconv -f UTF-32LE -t UTF-8 /dev/vcsu1", check=False)
        size, _, cells = s.partition("\n")
        if not cells:
            return ""  # no connection just now: the address changes
        cols = int(size.split()[1])
        return "\n".join(cells[i:i + cols].rstrip() for i in range(0, len(cells), cols))

    def wait(self, *want, gone=(), timeout=60):
        end = time.monotonic() + timeout
        s = ""
        while time.monotonic() < end:
            s = self.text() or s
            if all(w in s for w in want) and not any(g in s for g in gone):
                return s
            time.sleep(1)
        raise Failed(f"no {want!r} (or still {gone!r}) on tty1:\n{s}")

    def tell(self, *lines):
        with socket.socket(socket.AF_UNIX) as m:
            m.connect(self.monitor)
            for x in lines:
                m.sendall((x + "\n").encode())
                time.sleep(0.15)
            time.sleep(0.5)

    def key(self, *names):
        self.tell(*[f"sendkey {n}" for n in names])

    def type(self, s):
        self.key(*[SENDKEY.get(c) or (f"shift-{c.lower()}" if c.isupper() else c) for c in s])

    def focus(self, text, limit=25):
        for name in ["down"] * limit + ["up"] * limit:
            if any("> " in r and text in r.split("> ", 1)[1] for r in self.text().split("\n")):
                return
            self.key(name)
        raise Failed(f"cannot choose {text!r} on tty1:\n{self.text()}")

    def shot(self, name):
        """A picture of the screen, as PNG."""
        ppm, png = os.path.join(self.shots, "tty1.ppm"), os.path.join(self.shots, name + ".png")
        time.sleep(1)
        self.tell(f"screendump {ppm}")
        time.sleep(1)
        with open(ppm, "rb") as f:
            _, size, _, px = f.read().split(b"\n", 3)
        w, h = map(int, size.split())
        rows = b"".join(b"\0" + px[y * w * 3:(y + 1) * w * 3] for y in range(h))

        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
        with open(png, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                    + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))

    def secret(self, s=PASSWORD):
        self.type(s)
        if s in self.text():
            raise Failed("the password is on tty1")
        self.type("\n")

    def management(self):
        self.wait("Server management", "Password", "F3 command line")

    def enter(self):
        """Logs in to the management."""
        self.management()
        self.type("anna\n")
        self.secret()
        self.wait("Summary", "Command line", "F2 language")

    def shell(self):
        """Logs in to the system at the ordinary log-in."""
        self.wait("login:", gone=["Server management"])
        self.type("anna\n")
        self.wait("Password:")
        self.secret()
        self.wait("To manage the server, type menu", "]$")

    def broken(self, on):
        """A program that ends at once: /usr is read-only, so by a drop-in."""
        d = "/run/systemd/system/kinolune-console@.service.d"
        self.vm(f"mkdir -p {d} && printf '[Service]\\nExecStart=\\nExecStart=/usr/bin/false\\n' > {d}/broken.conf" if on
                else f"rm {d}/broken.conf")
        self.vm("systemctl daemon-reload")


def usual_does_not_disturb(t, unit):
    """A start of the usual log-in of tty1 leaves `unit` on the screen."""
    pid = t.vm(f"systemctl show -p MainPID --value {unit}").strip()
    t.vm("systemctl start autovt@tty1.service getty@tty1.service; systemctl restart getty.target; sleep 2")
    if pid == "0" or t.vm(f"systemctl show -p MainPID --value {unit}").strip() != pid:
        raise Failed(f"{unit} lost the screen:\n" + t.vm("journalctl -b --no-pager -n 30"))


def tty1_screen(t):
    """The first boot shows the management; the way to the command line and back."""
    t.management()
    usual_does_not_disturb(t, UNIT)
    t.management()
    t.shot("01-first-boot-management")
    t.key("f3")
    t.wait("Log in to use the command line", "login:", gone=["Server management"])
    t.shot("02-command-line-log-in")
    t.shell()
    usual_does_not_disturb(t, "kinolune-login@tty1.service")
    t.wait("To manage the server, type menu", "]$")
    t.shot("03-logged-in")
    t.type("menu\n")
    t.wait("Server management", "Ctrl+C quit")
    t.shot("04-menu-from-the-shell")
    t.secret()  # the name is there already
    t.wait("Summary", "Command line", "F2 language")
    t.shot("05-management-in-the-shell")
    t.key("0", "ret")
    t.wait("back in the terminal", "type menu")
    t.key("ret")
    t.wait("]$", gone=["Summary"])
    t.shot("06-back-in-the-shell")
    t.type("exit\n")
    t.management()
    t.shot("07-after-exit-management")

    t.enter()
    t.type("4")
    if "•" not in t.wait("Media server"):
        raise Failed("no signs of the font of the screen")
    # The kernel must not write over the screen: an error and what the log-ins
    # over SSH leave in the audit log meanwhile.
    t.vm("echo '<3>kinolune e2e' > /dev/kmsg")
    time.sleep(3)
    s = t.text()
    if "kinolune e2e" in s or "audit:" in s or "Media server" not in s:
        raise Failed("kernel messages on tty1:\n" + s)
    t.shot("08-services")
    # F9: the next size of the text, without rights and without leaving; the
    # program comes back with the one chosen last.
    size = lambda: t.vm("stty size -F /dev/tty1").split()  # noqa: E731
    sizes = [size()]
    for n in range(3):
        t.key("f9")
        time.sleep(2)
        sizes.append(size())
        if "•" not in t.wait("Media server"):
            raise Failed("signs are lost with the other size")
        t.shot(f"08-text-size-{n + 1}")
    if sizes[0] == sizes[1] or sizes[3] not in sizes[:2] or any(int(r) < 24 or int(c) < 80 for r, c in sizes):
        raise Failed(f"sizes of the screen: {sizes}")
    t.key("f9")
    time.sleep(2)
    chosen = size()
    if t.vm("cat /var/lib/kinolune-console/font").strip() not in ("ter-v16n", "ter-v24n", "ter-v32n"):
        raise Failed("the size is not remembered")
    t.type("0\n")
    t.wait("The ordinary log-in of the system appears", "exit")
    t.shot("09-command-line-page")
    t.key("ret")
    t.shell()
    t.type("exit\n")
    t.management()
    if size() != chosen:
        raise Failed(f"another size after the log-in: {size()}, not {chosen}")


def tty1_broken(t):
    """Neither a broken program nor a stopped alpha-admin leaves a dead screen."""
    t.broken(True)
    t.vm(f"systemctl restart {UNIT}")
    t.wait("The management screen does not start", "login:")
    t.shot("10-broken-program-log-in")
    t.shell()
    t.broken(False)
    t.type("exit\n")
    t.management()
    t.vm("systemctl stop alpha-admin.service")
    t.wait("Server management does not answer", "F3 command line")
    t.shot("11-alpha-admin-stopped")
    t.wait("The management service does not answer", "login:", timeout=150)
    t.shot("12-alpha-admin-stopped-log-in")
    t.vm("systemctl start alpha-admin.service")
    t.shell()
    t.type("exit\n")
    t.management()


def tty1_address(t, addr, end):
    """Changes the address on the screen: keep, wait (nobody confirms), start
    (the script goes on while the trial runs) or silent (a router and a name
    server that are not there: told, and Enter goes back)."""
    t.enter()
    t.type("5\n")
    t.focus("Wired")
    t.key("ret")
    t.wait("Change address")
    t.shot(f"20-{end}-network")
    t.focus("Change address")
    t.key("ret")
    s = t.wait("Server address", "IPv4")
    if "< Manual >" not in s:
        t.focus("IPv4")
        t.key("spc")
        t.wait("< Manual >")
    t.focus("Address ")
    t.key("ctrl-u")
    t.type(addr)
    if end == "silent":
        for label in ("Gateway ", "DNS servers"):
            t.focus(label)
            t.key("ctrl-u")
            t.type("10.0.2.99")
    t.shot(f"21-{end}-form")
    t.focus("Next")
    t.key("ret")
    t.wait("Try the new settings?", addr, "> Cancel")
    t.shot(f"22-{end}-question")
    t.key("down", "ret")
    if end == "silent":
        t.wait("New address: " + addr, "The router 10.0.2.99 does not answer", "The server does not find sites", "> Go back")
        t.shot("23-silent-countdown")
        t.key("ret")
        t.wait("The previous settings are back")
        t.key("ctrl-c")
        t.wait("Leave server management?")
        t.key("down", "ret")
        t.management()
        return
    t.wait("New address: " + addr, "s left", "The router 10.0.2.2 answers", "The server finds sites by name", "> Keep the new address")
    t.shot(f"23-{end}-countdown")
    if end == "start":
        return
    if end == "wait":
        t.wait("The previous settings are back", timeout=90)
    else:
        t.key("ret")  # it is chosen already
        t.wait("The new address is saved", addr)
    t.shot(f"24-{end}-end")
    t.key("ctrl-c")
    t.wait("Leave server management?")
    t.key("down", "ret")
    t.management()


def tty1(command, monitor, shots, step, *args):
    {"screen": tty1_screen, "broken": tty1_broken, "address": tty1_address}[step](Tty1(command, monitor, shots), *args)


if __name__ == "__main__":
    split = sys.argv.index("--")
    step, args = sys.argv[1], sys.argv[2:split]
    try:
        {"pool": pool, "opening": opening, "journal": journal, "address": address, "keep": keep, "update": update, "rollback": rollback,
         "tty1": tty1}[step](sys.argv[split + 1:], *args)
    except Failed as e:
        sys.exit(f"FAILED {step}: {e}")
