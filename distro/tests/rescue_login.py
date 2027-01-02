# SPDX-License-Identifier: MPL-2.0
"""Steps of rescue-login.sh, see there. Runs as root in the container.

The keyboard and the screen are a pseudo-terminal; rescue.service and
emergency.service are the real units, only their terminal is another one.
"""

import os
import pty
import select
import subprocess
import sys
import time

PW = "Rescue-pass-1"
STOCK = "/run/systemd/system/{}.service.d/90-stock.conf"
ENFORCING = os.path.exists("/sys/fs/selinux/enforce") and open("/sys/fs/selinux/enforce").read().strip() == "1"


def sh(cmd, stdin=None, check=True):
    r = subprocess.run(["bash", "-c", cmd], input=stdin, capture_output=True, text=True)
    if check and r.returncode:
        sys.exit(f"FAIL: {cmd}: {r.stdout}{r.stderr}")
    return r.stdout.strip()


class Screen:
    """One start of the unit MODE, seen by the person at the computer."""

    def __init__(self, mode, lang="en_US"):
        self.mode, self.seen = mode, ""
        with open("/etc/locale.conf", "w") as f:
            f.write(f"LANG={lang}.UTF-8\n")
        self.fd, self.slave = pty.openpty()
        if ENFORCING:
            # As the terminal of a person has it: systemd may not open that of a service.
            sh(f"chcon -t user_devpts_t {os.ttyname(self.slave)}")
        d = f"/run/systemd/system/{mode}.service.d"
        os.makedirs(d, exist_ok=True)
        with open(d + "/80-test.conf", "w") as f:
            # The container has no fonts of a screen: a serial line then.
            f.write(f"[Service]\nTTYPath={os.ttyname(self.slave)}\nEnvironment=TERM=vt220\n")
        sh("systemctl daemon-reload")
        sh(f"systemctl reset-failed {mode}.service", check=False)
        sh(f"systemctl start --no-block {mode}.service")

    def wait(self, text, timeout=30):
        end = time.monotonic() + timeout
        while text not in self.seen:
            if time.monotonic() > end:
                sys.exit(f"FAIL: no '{text}' in the {self.mode} mode; the screen:\n{self.seen}\n"
                         + sh(f"systemctl status {self.mode}.service --no-pager; journalctl -b --no-pager -n 20", check=False))
            if select.select([self.fd], [], [], 0.3)[0]:
                self.seen += os.read(self.fd, 65536).decode("utf-8", "replace")
        before, self.seen = self.seen.split(text, 1)
        return before

    def type(self, text):
        time.sleep(0.2)
        os.write(self.fd, text.encode())

    def sign_in(self, name, password):
        self.wait("Administrator: ")
        self.type(name + "\n")
        self.wait("Password: ")
        self.type(password + "\n")

    def shell(self):
        """The command line that opened: who is it, and leave it."""
        self.type("\n")  # «Press Enter for maintenance»
        self.type("echo I-AM-$(id -u)-$((40 + 2))\n")
        self.wait("I-AM-0-42")
        if ENFORCING:
            self.type("echo DOMAIN-$(id -Z)-$((40 + 2))\n")
            domain = self.wait("-42").rsplit("DOMAIN-", 1)[-1]
            if ":unconfined_t:" not in domain:
                sys.exit(f"FAIL: the shell runs as {domain}, not as an administrator's")
        self.type("exit\n")
        self.close()

    def close(self):
        end = time.monotonic() + 30
        while sh(f"systemctl is-active {self.mode}.service", check=False) not in ("inactive", "failed"):
            if time.monotonic() > end:
                sys.exit(f"FAIL: {self.mode}.service does not end")
            if select.select([self.fd], [], [], 0.3)[0]:
                os.read(self.fd, 65536)

    def stop(self):
        sh(f"systemctl kill -s KILL {self.mode}.service; systemctl stop {self.mode}.service", check=False)
        os.close(self.slave)
        os.close(self.fd)


def ok(text):
    print("ok:", text, flush=True)


# An installed server has a chosen language, and it goes before locale.conf (BUG-963): put away
# until the end, or every step would speak it.
INFO = "/var/lib/alpha/install.json"
kept = open(INFO, encoding="utf-8").read() if os.path.exists(INFO) else None
if kept is not None:
    os.unlink(INFO)

sh("useradd -m -G wheel anna; useradd -m boris; useradd -m -G wheel empty; useradd -m -G wheel locked; passwd -d empty; "
   "useradd -r -G wheel robot")
sh("chpasswd", stdin=f"anna:{PW}\nboris:{PW}\nlocked:{PW}\nrobot:{PW}\n")
sh("usermod -L locked")
# A rule that lets anna use sudo without a password must not open this door.
sh("echo 'anna ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/anna; chmod 0440 /etc/sudoers.d/anna")
assert sh("getent shadow root | cut -d: -f2")[:1] in "*!", "root is not locked, nothing is proved"

# What it was before: the shell of systemd only says that root is locked.
for mode in ("rescue", "emergency"):
    os.makedirs(os.path.dirname(STOCK.format(mode)), exist_ok=True)
    with open(STOCK.format(mode), "w") as f:
        f.write(f"[Service]\nExecStart=\nExecStart=-/usr/lib/systemd/systemd-sulogin-shell {mode}\n")
s = Screen("rescue")
s.wait("root account is locked")
s.stop()
for mode in ("rescue", "emergency"):
    os.unlink(STOCK.format(mode))
ok("without our login nobody gets in: root is locked")

for mode in ("rescue", "emergency"):
    s = Screen(mode)
    if mode == "emergency":  # the recovery screen comes first (DIST-039)
        s.wait("Command line, for an administrator")
        while "> Command line" not in s.seen:
            s.type("\x1b[B")
            s.wait("Enter run")
            s.type("x")  # draws the screen again
            time.sleep(0.3)
            if select.select([s.fd], [], [], 1)[0]:
                s.seen += os.read(s.fd, 65536).decode("utf-8", "replace")
        s.type("\n")
    s.wait("recovery mode")
    s.sign_in("anna", PW)
    s.wait("bootc rollback")
    s.shell()
    s.stop()
    ok(f"{mode}: an administrator gets the root shell with their password; exit goes on with the start")

s = Screen("rescue")
for name, password, why in (
        ("anna", "wrong", "a wrong password"), ("anna", "", "no password, whatever sudo allows"),
        ("boris", PW, "a person who is not an administrator"), ("empty", "", "an administrator without a password"),
        ("locked", PW, "a locked administrator"), ("robot", PW, "a system account"),
        ("root", "", "root itself"), ("nosuchname", PW, "an unknown name"),
        ("-c id", PW, "an option instead of a name"), (".*", PW, "a pattern instead of a name"),
        ("$(id)", PW, "a command instead of a name")):
    s.sign_in(name, password)
    before = s.wait("Wrong name or password")
    if "maintenance" in before or "I-AM" in before:
        sys.exit(f"FAIL: {why} opened the shell")
    ok(f"refused: {why}")
s.sign_in("anna", PW)
s.wait("bootc rollback")
s.shell()
s.stop()
ok("the right password still works after the refusals")

s = Screen("rescue")
s.wait("Administrator: ")
s.type("\x04")
s.close()
s.stop()
ok("Ctrl+D goes on with the usual start")

# The keys that end a program: a slip of the hand must not leave a dead screen.
s = Screen("rescue")
s.wait("Administrator: ")
for key in "\x03\x1c\x1a":
    s.type("ann" + key)  # the half of a name goes away with it
s.type("anna\n")
s.wait("Password: ")
for key in "\x03\x1c\x1a":
    s.type("half" + key)
s.type(PW + "\n")
s.wait("bootc rollback")
s.type("\n")
s.type("sleep 300; echo STOPPED-$((40 + 2))\n")  # the shell itself has Ctrl+C again
time.sleep(1)
s.type("\x03")
s.type("echo AFTER-$((40 + 2))\n")
if "STOPPED-42" in s.wait("AFTER-42"):
    sys.exit("FAIL: Ctrl+C in the shell went on with the line")
s.shell()
s.stop()
ok("Ctrl+C, Ctrl+\\ and Ctrl+Z do not end the login; in the shell Ctrl+C works")

# A backslash, spaces at the ends and letters outside ASCII are part of the password.
for hard in (r" a\b\\ $HOME `id` '\"  ", "Пароль-їжак-1"):
    sh("chpasswd", stdin=f"anna:{hard}\n")
    s = Screen("rescue")
    s.sign_in("anna", hard)
    s.wait("bootc rollback")
    s.shell()
    s.stop()
sh("chpasswd", stdin=f"anna:{PW}\n")
ok("passwords with signs, spaces and Cyrillic")

for lang, title, name, password, after in (
        ("ru_RU", "режим восстановления", "Администратор: ", "Пароль: ", "Командная строка root"),
        ("uk_UA", "режим відновлення", "Адміністратор: ", "Пароль: ", "Командний рядок root"),
        ("de_DE", "recovery mode", "Administrator: ", "Password: ", "Command line of root")):
    s = Screen("rescue", lang)
    s.wait(title)
    s.wait(name)
    s.type("anna\n")
    s.wait(password)
    s.type(PW + "\n")
    s.wait(after)
    s.shell()
    s.stop()
ok("Russian, Ukrainian, and English for the rest")

# BUG-963: on a server locale.conf names no language, the chosen one is in install.json.
os.makedirs(os.path.dirname(INFO), exist_ok=True)
with open(INFO, "w", encoding="utf-8") as f:
    f.write('{\n  "language": "uk"\n}\n')
s = Screen("rescue", "C")
s.wait("режим відновлення")
s.stop()
os.unlink(INFO)
ok("a server: the language chosen at the installation")

journal = sh("journalctl -b --no-pager")
if PW in journal:
    sys.exit("FAIL: the password is in the journal")
if "anna opened the rescue shell" not in journal or "refused in the rescue mode" not in journal:
    sys.exit("FAIL: the journal does not say who came in")
ok("the journal names the administrator and the refusals, never the password")

sh("chpasswd", stdin="root:Root-pass-1\n")
s = Screen("rescue")
s.wait("root password")
s.type("Root-pass-1\n")
s.shell()
s.stop()
sh("passwd -l root")
ok("whoever gave root a password is asked for that one")

# On an installed machine there is the administrator of the installer, too.
others = [u for u in sh("getent group wheel | cut -d: -f4").split(",")
          if u and sh(f"getent shadow {u} | cut -d: -f2").startswith("$")]
for u in others:
    sh(f"usermod -L {u}")
s = Screen("rescue")
s.wait("No administrator with a password")
s.wait("locked")
s.stop()
for u in others:
    sh(f"usermod -U {u}")
ok("no administrator: the ways that are left are named")

if kept is not None:
    with open(INFO, "w", encoding="utf-8") as f:
        f.write(kept)
