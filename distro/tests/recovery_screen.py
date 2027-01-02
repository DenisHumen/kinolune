# SPDX-License-Identifier: MPL-2.0
"""Steps of recovery-screen.sh, see there."""

import fcntl
import os
import pty
import re
import select
import shutil
import struct
import subprocess
import sys
import termios
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAM = f"{HERE}/../rootfs/usr/libexec/alpha/kinolune-recovery"
GREEN = f"{HERE}/../rootfs/usr/lib/greenboot/green.d/46_kinolune_recovery.sh"
UPDATE = "--update" in sys.argv
ROOT = "11111111-2222-3333-4444-555555555555"
LUKS = "66666666-7777-8888-9999-000000000000"
W = "/tmp/recovery"
failed = []


def check(what, good, detail=""):
    print("ok:" if good else "FAIL:", what, "" if good else detail, flush=True)
    if not good:
        failed.append(what)


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


def machine(lang="ru", entries=2, root=True, luks=False, opened=True, ostree=True):
    """A computer in trouble: its boot partition, disks and kernel command line."""
    shutil.rmtree(W, ignore_errors=True)
    os.makedirs(f"{W}/boot/grub2")
    for i in range(entries):
        write(f"{W}/boot/loader/entries/ostree-{i}.conf", "title x\n")
    env("create")
    if lang:
        env("set", f"kinolune_lang={lang}")
    os.makedirs(f"{W}/dev/disk/by-uuid")
    os.makedirs(f"{W}/sysroot" + ("/ostree" if ostree else ""))
    if luks and root:
        write(f"{W}/dev/disk/by-uuid/{LUKS}", "")
    if root and (opened or not luks):
        write(f"{W}/dev/disk/by-uuid/{ROOT}", "")
    write(f"{W}/cmdline", f"quiet root=UUID={ROOT} rw" + (f" rd.luks.uuid={LUKS}" if luks else "") + "\n")
    # What a restart would be is only written down.
    write(f"{W}/bin/systemctl", f'#!/bin/sh\ncase "$1" in\n'
          'list-units) echo "srv-films.mount loaded failed failed Films";;\n'
          'show) echo "Folder with films";;\n'
          f'*) echo "$*" >> {W}/done;;\nesac\n', 0o755)
    write(f"{W}/bin/journalctl", '#!/bin/sh\nfor i in $(seq 1 60); do printf "line %s \\033[31mred\\n" "$i"; done\n', 0o755)
    write(f"{W}/bin/setfont", f'#!/bin/sh\necho "$1" >> {W}/fonts\n', 0o755)


def env(*args):
    return subprocess.run(["grub2-editenv", f"{W}/boot/grub2/grubenv", *args], check=True,
                          capture_output=True, text=True).stdout


def done():
    return open(f"{W}/done").read().strip() if os.path.exists(f"{W}/done") else ""


class Screen:
    def __init__(self, mode="start", size=(24, 80), term="linux", countdown=30, program=PROGRAM):
        self.raw = ""
        pid, self.fd = pty.fork()
        if pid == 0:
            time.sleep(0.2)  # the size is set by then
            os.execve("/usr/bin/bash", ["bash", program, mode], {
                "PATH": f"{W}/bin:/usr/bin:/usr/sbin", "TERM": term,
                "KINOLUNE_RECOVERY_BOOT": f"{W}/boot", "KINOLUNE_RECOVERY_DEV": f"{W}/dev",
                "KINOLUNE_RECOVERY_SYSROOT": f"{W}/sysroot", "KINOLUNE_RECOVERY_CMDLINE": f"{W}/cmdline",
                "KINOLUNE_RECOVERY_COUNTDOWN": str(countdown)})
        self.pid = pid
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", *size, 0, 0))
        self.read(1.0)

    def read(self, seconds):
        end = time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            if select.select([self.fd], [], [], left)[0]:
                try:
                    self.raw += os.read(self.fd, 65536).decode()
                except OSError:
                    return

    def press(self, keys, seconds=0.5):
        os.write(self.fd, keys.encode())
        self.read(seconds)

    def text(self):
        """The last screen drawn; the focus is «>» and inverted."""
        last = self.raw.rsplit("\x1b[H\x1b[2J", 1)[-1]
        plain = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", last).replace("\r", "")
        return "\n".join(x.rstrip() for x in plain.split("\n")) + "\n"

    def ended(self):
        for _ in range(30):
            if os.waitpid(self.pid, os.WNOHANG)[0]:
                return True
            time.sleep(0.1)
        return False

    def close(self):
        os.close(self.fd)
        if not self.ended():
            os.kill(self.pid, 9)
            os.waitpid(self.pid, 0)


def golden(name, screen, size=(24, 80)):
    got, path = screen.text(), f"{HERE}/golden/recovery-{name}.txt"
    lines = got.rstrip("\n").split("\n")
    check(f"{name}: fits {size[1]}x{size[0]}", len(lines) == size[0] and max(map(len, lines)) <= size[1],
          f"{len(lines)} lines, {max(map(len, lines))} wide")
    if UPDATE:
        write(path, got)
        return
    want = open(path).read() if os.path.exists(path) else ""
    check(f"{name}: looks as in golden/", got == want, "\n" + got)


DOWN, UP = "\x1b[B", "\x1b[A"

for lang in ("ru", "uk", "en"):
    machine(lang, root=False)
    s = Screen()
    golden(f"{lang}-disk", s)
    s.close()
    machine(lang, luks=True, opened=False)
    s = Screen()
    golden(f"{lang}-locked", s)
    s.close()
    machine(lang, ostree=False)
    s = Screen()
    golden(f"{lang}-files", s)
    s.close()
    machine(lang)
    s = Screen("start", countdown=90)
    shown = s.text()
    check(f"{lang}-version: the countdown is on the screen", "90" in shown or "89" in shown, shown)
    s.press("x")
    golden(f"{lang}-version", s)
    s.close()

machine("ru", root=False)
s = Screen(size=(60, 200))
golden("ru-disk-200", s, (60, 200))
s.close()
machine("en", root=False)
s = Screen(term="vt220")
golden("en-disk-serial", s)
s.close()
write("/etc/locale.conf", "LANG=ru_RU.UTF-8\n")
machine("ru")
s = Screen("emergency")
golden("ru-part", s)
s.close()
# BUG-963: on a server locale.conf names no language, and /var may not be there.
write("/etc/locale.conf", 'LANG="C.UTF-8"\n')
machine("uk")
s = Screen("emergency")
check("emergency: the language from the boot partition", "Система не запустилася" in s.text(), s.text())
s.close()
write("/var/lib/alpha/install.json", '{\n  "language": "ru"\n}\n')
machine("uk")
s = Screen("emergency")
check("emergency: the language chosen last is the one of the server", "Система не запустилась" in s.text(), s.text())
s.press("l")
check("the log: its end, without control characters", "line 60 [31mred" in s.text() and "\x1b[31m" not in s.raw, s.text())
s.press(UP)
check("the log scrolls", "line 60" not in s.text() and "line 59" in s.text(), s.text())
s.press("\x1b")
check("Esc goes back from the log", "> Перезагрузить" in s.text(), s.text())
s.press(DOWN)
s.press("\n")
check("the previous version is asked for and the computer restarts in order", s.ended() and done() == "reboot", done())
check("GRUB is told once", "kinolune_previous=1" in env("list") and "kinolune_recovered" not in env("list"), env("list"))
os.close(s.fd)

machine("ru", root=False)
s = Screen()
s.press("\x03")
check("Ctrl+C does not open anything", not done() and "> Перезагрузить" in s.text(), s.text())
s.press("\n")
check("Enter restarts", s.ended() and done() == "reboot --force", done())
os.close(s.fd)
machine("ru", root=False)
s = Screen()
s.press(DOWN + DOWN + DOWN)
s.press("\n")
check("the last row turns off", s.ended() and done() == "poweroff --force", done())
os.close(s.fd)

machine("ru")
s = Screen(countdown=2)
s.read(3)
check("nobody near: the previous version by itself", s.ended() and done() == "reboot --force", done())
check("and the next time it waits for a person", "kinolune_recovered=1" in env("list"), env("list"))
os.close(s.fd)
env("unset", "kinolune_previous")
os.unlink(f"{W}/done")
s = Screen(countdown=2)
s.read(3)
check("the second trouble in a row: no countdown", not done() and "> Перезагрузить" in s.text(), s.text())
s.close()

cfg = open(f"{W}/boot/grub2/custom.cfg").read()
check("custom.cfg is written once", cfg.count("set default=1") == 1, cfg)
r = subprocess.run(["grub2-script-check", f"{W}/boot/grub2/custom.cfg"], capture_output=True, text=True)
check("GRUB understands it", r.returncode == 0, r.stderr)

machine("ru")
s = Screen(countdown=2)
s.press("\n")
s.read(3)
check("any key stops the countdown for good and does nothing else", not done(), done())
s.close()
machine("ru", entries=1)
s = Screen(countdown=2)
s.read(3)
check("no previous version: it is not offered", not done() and "прежнюю" not in s.text(), s.text())
s.close()
# BUG-964: at the start the kernel has no text screen until something is written on it.
machine("ru", root=False)
write(f"{W}/bin/setfont", f'#!/bin/sh\necho "$1" >> {W}/fonts\n[ "$(wc -l < {W}/fonts)" -gt 3 ]\n', 0o755)
s = Screen()
check("the font is set once the screen is there", "Система не запустилась" in s.text(), s.text())
s.close()
machine("xx", root=False)
s = Screen()
check("an unknown language is English", "The system did not start" in s.text(), s.text())
s.close()

machine("ru")
env("set", "kinolune_recovered=1")
subprocess.run(["bash", GREEN], check=True, env={"PATH": "/usr/bin", "KINOLUNE_GRUBENV": f"{W}/boot/grub2/grubenv",
                                                  "KINOLUNE_LANGUAGE": f"{HERE}/../rootfs/usr/libexec/alpha/kinolune-language"})
check("a good start: the language is kept, the countdown is allowed again",
      "kinolune_lang=ru" in env("list") and "recovered" not in env("list"), env("list"))

sys.exit(1 if failed else 0)
