# SPDX-License-Identifier: MPL-2.0
"""Checks of container-e2e.sh, see there."""

import os
import signal
import subprocess
import sys
import time

from term import Failed, Terminal

EXE, SOCK, LOG = sys.argv[1:]
PASSWORD = "correct horse"  # of the demo server
ENV = {"TERM": "xterm-256color", "LANG": "ru_RU.UTF-8", "USER": "anna"}
SECTIONS = ["Обзор", "Хранилище", "Общие папки", "Службы", "Сеть", "Обновления", "Пользователи", "Журнал", "Питание", "Командная строка"]


def start(cols=80, rows=24, args=(), **env):
    return Terminal([EXE, "--socket", SOCK, *args], cols, rows, {**ENV, **env})


def check(ok, what, t=None):
    if not ok:
        raise Failed(what + ("\n" + t.screen() if t else ""))


def log_in(t):
    t.wait("Управление сервером", "Пароль")
    t.type(PASSWORD)
    t.key("enter")
    t.wait("Обзор", "Питание", gone=["Пароль"])


def full_screen(cols, rows):
    t = start(cols, rows)
    t.wait("Управление сервером", "Пароль")
    t.type("wrong")
    t.key("enter")
    t.wait("Неверное имя или пароль")
    log_in(t)
    lines = t.screen().split("\n")
    left = (cols - 80) // 2
    check(lines[rows - 2].strip() == "─" * 80, "no line above the keys", t)
    check(all(not x[:left].strip() for x in lines), "the block is not in the middle", t)

    for i, name in enumerate(SECTIONS, 1):
        t.key(str(i % 10))
        s = t.wait("│ " + name, gone=["Загрузка"])
        check("> " + name in s, f"{name} is not chosen in the menu", t)

    # A person is added: a form, the password of the administrator, the server.
    t.key("7", "enter")
    t.focus("Добавить пользователя")
    t.key("enter")
    t.wait("Пользователи / ", "Создать пользователя")
    name = f"dina{cols}"
    t.type(name)
    t.key("tab", "tab")
    t.type("Dina-pass-1")
    t.key("tab")
    t.type("Dina-pass-1")
    t.key("tab", "tab")
    t.type(PASSWORD)
    t.focus("Создать пользователя")
    t.key("enter")
    t.wait("Добавить пользователя", "   " + name)

    # An update is installed only after its own page, where Cancel is chosen.
    t.key("esc", "6", "enter")
    t.focus("Установить сейчас")
    t.key("enter")
    s = t.wait("Отмена")
    check("> Отмена" in s, "Cancel is not chosen", t)
    t.key("enter")
    t.wait("Установить сейчас")

    # The journal of a service.
    t.key("esc", "8", "enter")
    t.focus("Медиасервер")
    t.key("enter")
    t.wait("Журнал / ")

    # The window changes while it works.
    t.resize(72, 20)
    t.wait("80×24", "72×20")
    t.resize(cols, rows)
    t.wait("Журнал / ")
    leave(t)


def leave(t):
    t.key("ctrl-c")
    if t.alt:
        t.wait("Выйти")
        t.focus("Выйти")
        t.key("enter")
    check(t.end() == 0, "the exit code is not 0", t)
    check(not t.alt, "the screen was not given back")
    check(b"\x1b[?25h" in t.raw, "the cursor was not given back")
    check(b"\x1b]11" not in t.raw, "the terminal was asked for its colours")
    for p in (PASSWORD, "Dina-pass-1"):
        check(p.encode() not in t.raw, "a password was on the screen")


def signals():
    for sig in (signal.SIGTERM, signal.SIGHUP):
        t = start()
        log_in(t)
        os.kill(t.pid, sig)
        check(t.end() == 0, f"{sig!r}: the exit code is not 0")
        check(not t.alt and b"\x1b[?25h" in t.raw, f"{sig!r}: the terminal was not given back")


def hangups():
    """The terminal is gone (an SSH connection broke): no session is left."""
    for i in range(6):
        time.sleep(6)  # the server allows ten log-ins a minute
        plain = i % 2
        t = start(**({"NO_COLOR": "1"} if plain else {}))
        if plain:
            t.wait("Пароль:")
            t.key(PASSWORD, "enter")
            t.wait("Номер:")
        else:
            log_in(t)
        os.close(t.fd)
        end = time.monotonic() + 10
        while not os.waitpid(t.pid, os.WNOHANG)[0]:
            check(time.monotonic() < end, "still running without a terminal")
            time.sleep(0.05)
        with open(LOG, encoding="utf-8") as f:
            log = f.read()
        ins, outs = log.count("msg=login user="), log.count("msg=logout ")
        check(ins and ins == outs, f"{'plain' if plain else 'full screen'}: {ins} log-ins, {outs} log-outs")


def plain():
    t = start(rows=200, NO_COLOR="1")
    t.wait("Пароль:")
    t.key(PASSWORD, "enter")
    t.wait("9) Питание", "10) Командная строка", "Номер:")
    t.key("5", "enter")
    t.wait("Сетевые порты", "0) Назад")
    t.key("0", "enter")
    t.wait("0) Выйти")
    t.key("0", "enter")
    check(t.end() == 0, "plain: the exit code is not 0", t)
    check(b"\x1b" not in t.raw, f"plain: control sequences: {t.raw[max(t.raw.find(27) - 40, 0):][:120]!r}")
    check(PASSWORD.encode() not in t.raw, "plain: the password was shown")


def consoles():
    t = start(TERM="linux")
    log_in(t)
    t.key("4")
    s = t.wait("• Медиасервер")
    check("●" not in s and "○" not in s, "signs the font of the screen does not have", t)
    leave(t)
    t = start(LANG="C", LC_ALL="C")
    t.wait("Password")
    check(all(ord(c) < 128 for c in t.screen()), "not only ASCII", t)
    t.key("ctrl-c")
    t.end()


def not_a_terminal():
    r = subprocess.run([EXE, "--socket", SOCK], input=PASSWORD, capture_output=True, text=True)
    check(r.returncode == 2 and not r.stdout, f"a password from a pipe: {r}")


def command_line():
    """The way to the ordinary terminal: the number tells systemd what to do."""
    t = start(args=["--screen"], TERM="linux")
    t.wait("F3 командная строка")
    t.key("\x1b[[C")  # F3 of a Linux console
    check(t.end() == 3, "F3 before the log-in: the exit code is not 3", t)
    t = start(args=["--screen"])
    t.wait("Имя")
    t.type("anna")
    t.key("tab")
    log_in(t)
    t.key("f3")
    t.wait("наберите menu", "exit")
    t.key("enter")
    check(t.end() == 3, "the exit code is not 3", t)
    t = start()
    log_in(t)
    t.key("0", "enter")
    t.wait("вы вернётесь в терминал")
    t.key("enter")
    check(t.end() == 0 and not t.alt, "over SSH: the exit code is not 0", t)
    t = start(args=["--screen", "--socket", "/nonexistent"], TERM="linux")
    t.wait("не отвечает", "F3 командная строка")
    t.key("ctrl-c")  # the server's own screen does not end like this
    t.settle(1)
    t.key("\x1b[[C")
    check(t.end() == 3, "F3 without the server: the exit code is not 3", t)


def main():
    for name, run in [("80x24", lambda: full_screen(80, 24)), ("200x60", lambda: full_screen(200, 60)),
                      ("signals", signals), ("plain", plain), ("command line", command_line), ("hangups", hangups), ("consoles", consoles), ("not a terminal", not_a_terminal)]:
        run()
        print("OK", name, flush=True)


if __name__ == "__main__":
    try:
        main()
    except Failed as e:
        sys.exit(f"FAILED: {e}")
