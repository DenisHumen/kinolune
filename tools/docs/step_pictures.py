# SPDX-License-Identifier: MPL-2.0
"""Drawings of the step-by-step guides (DOC-011): docs/screenshots/steps/<lang>/*.svg.

    python3 -I tools/docs/step_pictures.py [--check]

Windows of other systems are not photographed: these are plain drawings of our
own, without their logos or looks, with the words a person has to find. Our own
screens next to them are real (tools/qa/web-setup/steps.sh and
clients/flutter/app/test/step_guide_screenshots_test.dart). --check fails when
a file differs from what this script draws.
"""

import sys
from html import escape
from pathlib import Path

OUT = Path(__file__).resolve().parents[2] / "docs/screenshots/steps"
LANGS = ("en", "ru", "uk")
W = 640
SANS = "system-ui, -apple-system, 'Segoe UI', Roboto, 'Noto Sans', sans-serif"
MONO = "ui-monospace, 'Cascadia Mono', Menlo, Consolas, 'DejaVu Sans Mono', monospace"


def text(x, y, s, size=16, fill="#f2f2f5", weight=400, anchor="start", font=SANS, keep=False):
    space = ' xml:space="preserve"' if keep else ""
    return (
        f'<text x="{x}" y="{y}" font-family="{escape(font)}" font-size="{size}" '
        f'font-weight="{weight}" fill="{fill}" text-anchor="{anchor}"{space}>{escape(s)}</text>'
    )


def box(x, y, w, h, fill="#1c1c21", r=14, stroke="#34343c"):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}" stroke="{stroke}"/>'


def svg(height, title, body):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {height}" width="{W}" height="{height}" role="img">'
        "<!-- SPDX-" "License-Identifier: MPL-2.0 -->\n"  # split: not this file's header; reuse reads to the end of the line
        f"<title>{escape(title)}</title>"
        f'<rect width="{W}" height="{height}" rx="20" fill="#0b0b0e"/>' + "".join(body) + "</svg>\n"
    )


def press(x, y, w, s, h=44):
    """What to press: the only light thing in a drawing."""
    return box(x, y, w, h, "#f2f2f5", h // 2, "#f2f2f5") + text(
        x + w / 2, y + h / 2 + 6, s, 16, "#0b0b0e", 600, "middle"
    )


def window(title, rows, height=None):
    """Lines of a window or a menu. "*text": press it; "v text": ticked; "- text": a title."""
    body, y = [], 84
    for row in rows:
        if row.startswith("*"):
            body.append(press(96, y - 2, 448, row[1:]))
        elif row.startswith("v "):
            body += [
                box(96, y - 2, 448, 44, "#26262d", 12),
                f'<path d="M116 {y + 20}l7 7 14-15" fill="none" stroke="#8fe3b0" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>',
                text(150, y + 26, row[2:]),
            ]
        elif row.startswith("- "):
            body.append(text(96, y + 26, row[2:], 14, "#a3a3ad"))
        else:
            body += [box(96, y - 2, 448, 44, "#1c1c21", 12), text(116, y + 26, row)]
        y += 54
    h = height or y + 30
    frame = [box(64, 24, 512, h - 48, "#141418", 18), text(96, 62, title, 16, "#a3a3ad", 600)]
    return svg(h, title, frame + body)


def terminal(title, lines):
    """Lines of a terminal; "> text": typed by the person; "! text": to look at."""
    size, step = 14, 22
    body, y = [], 84
    for line in lines:
        fill, s = "#c9c9d1", line
        if line.startswith("> "):
            fill, s = "#f2f2f5", "$ " + line[2:]
        elif line.startswith("! "):
            s = line[2:]
            body.append(box(40, y - 16, 560, step + 2, "#2a2a32", 6, "#8fe3b0"))
            fill = "#ffffff"
        body.append(text(52, y, s, size, fill, font=MONO, keep=True))
        y += step
    h = y + 20
    return svg(h, title, [box(24, 20, 592, h - 40, "#141418", 16), text(52, 54, title, 14, "#a3a3ad", 600)] + body)


def chip(x, y, w, h, label, kind):
    """A device of the home, drawn by its outline."""
    sign = {
        "pc": '<rect x="-26" y="-20" width="52" height="34" rx="4"/><path d="M-12 24h24M0 14v10"/>',
        "box": '<rect x="-16" y="-22" width="32" height="44" rx="5"/><path d="M-8 -10h16M-8 0h16"/>',
        "router": '<rect x="-28" y="-4" width="56" height="20" rx="6"/><path d="M-16 -4v-18M16 -4v-18M-14 6h.1M-4 6h.1"/>',
        "tv": '<rect x="-32" y="-22" width="64" height="38" rx="4"/><path d="M-14 24h28"/>',
        "phone": '<rect x="-12" y="-22" width="24" height="44" rx="5"/><path d="M-3 15h6"/>',
        "disk": '<rect x="-24" y="-14" width="48" height="28" rx="5"/><path d="M12 5h.1M-14 5h12"/>',
    }[kind]
    return (
        box(x, y, w, h, "#1c1c21", 18)
        + f'<g transform="translate({x + w / 2} {y + 46})" fill="none" stroke="#f2f2f5" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">{sign}</g>'
        + text(x + w / 2, y + h - 18, label, 13, "#c9c9d1", 500, "middle")
    )


def devices(title, left, middle, right):
    line = '<path d="M{} 100H{}" stroke="#8fe3b0" stroke-width="3" stroke-dasharray="2 9" stroke-linecap="round"/>'
    return svg(
        200,
        title,
        [
            line.format(200, 240),
            line.format(400, 440),
            chip(32, 44, 168, 112, *left),
            chip(240, 44, 160, 112, *middle),
            chip(440, 44, 168, 112, *right),
        ],
    )


CODE = "ABCD-EFGH-JKLM-NPQR"
DOCKER = "curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker"
SERVICE = "curl -fsSL https://kinolune.com/install.sh | sh -s -- --service"

# The words of a system in its own language, as it writes them (the same as in
# the tour of the app, app_*.arb «tour…»); our own lines are checked against
# their source in docs/site/scripts/step-guides.test.mjs.
T = {
    "en": {
        "terminal": "Terminal",
        "folder": "The folder with your films",
        "win-menu": ["Open", "Copy", "*Properties"],
        "props": "Properties",
        "win-sharing": ["General", "v Sharing", "*Share…"],
        "win-who-title": "Who may open the folder",
        "win-who": ["v anna", "*Share"],
        "win-net-title": "Network & internet",
        "win-net": ["Public network", "v Private network"],
        "mac-title": "System Settings",
        "mac-sharing": ["General", "Sharing", "v File Sharing"],
        "mac-folder-title": "File Sharing",
        "mac-folder": ["- Shared Folders", "v Films", "*+"],
        "mac-options-title": "Options…",
        "mac-options": ["- Windows File Sharing", "v anna"],
        "nas-title": "NAS",
        "nas": ["Settings", "File services", "v SMB"],
        "router-title": "Router",
        "router": ["- USB · File sharing · Samba", "v SMB", "anna · ••••••••"],
        "home": ("Computer with films", "Router", "TV"),
        "disk": ("Disk with films", "Router", "TV"),
        "one": "One home network",
        "boot-title": "Boot menu",
        "boot": ["SSD", "*UEFI: USB"],
        "docker-ask": [
            "Kinolune server will be installed with Docker:",
            "  - container kinolune-server, starts with the computer",
            "  - only your home network can connect",
            "! Continue? [Y/n]",
        ],
        "service-ask": [
            "Kinolune server will be installed as a system service:",
            "  - only your home network can connect",
            "! Continue? [Y/n]",
        ],
        "docker-done": ["Kinolune server is installed and running."],
        "service-done": ["Kinolune server 0.1.0-alpha.5 is installed and running."],
        "address": ["", "  On this computer:  http://localhost:8487", "! On other devices:  http://192.168.0.10:8487", "", f"! Setup code: {CODE}"],
        "samba": ["New SMB password:", "Retype new SMB password:", "! Added user anna."],
        "media-title": "Address line of the file manager",
        "installer": "Installer",
        "step": "Step {} of 7",
        "os-language": "Мова / Language / Язык",
        "os-disk": ["System disk", "Choose a disk. Everything on it will be erased."],
        "os-admin": ["Administrator", "User name", "Password", "Password again"],
        "os-confirm": ["Check and confirm", "To start, type the disk name sda:"],
        "os-done": ["Kinolune OS is installed", "Reboot", "Power off"],
        "gb": "GB",
    },
    "ru": {
        "terminal": "Терминал",
        "folder": "Папка с фильмами",
        "win-menu": ["Открыть", "Копировать", "*Свойства"],
        "props": "Свойства",
        "win-sharing": ["Общие", "v Доступ", "*Общий доступ…"],
        "win-who-title": "Кому открыть папку",
        "win-who": ["v anna", "*Поделиться"],
        "win-net-title": "Сеть и Интернет",
        "win-net": ["Общедоступная сеть", "v Частная сеть"],
        "mac-title": "Системные настройки",
        "mac-sharing": ["Основные", "Общий доступ", "v Общий доступ к файлам"],
        "mac-folder-title": "Общий доступ к файлам",
        "mac-folder": ["- Общие папки", "v Фильмы", "*+"],
        "mac-options-title": "Параметры…",
        "mac-options": ["- Общий доступ к файлам Windows", "v anna"],
        "nas-title": "NAS",
        "nas": ["Настройки", "Файловые службы", "v SMB"],
        "router-title": "Роутер",
        "router": ["- USB · Общий доступ к файлам · Samba", "v SMB", "anna · ••••••••"],
        "home": ("Компьютер с фильмами", "Роутер", "Телевизор"),
        "disk": ("Диск с фильмами", "Роутер", "Телевизор"),
        "one": "Одна домашняя сеть",
        "boot-title": "Boot menu",
        "boot": ["SSD", "*UEFI: USB"],
        "docker-ask": [
            "Сервер Kinolune будет установлен через Docker:",
            "  - контейнер kinolune-server, запускается вместе с компьютером",
            "  - подключиться можно только из домашней сети",
            "! Продолжить? [Y/n]",
        ],
        "service-ask": [
            "Сервер Kinolune будет установлен как системная служба:",
            "  - подключиться можно только из домашней сети",
            "! Продолжить? [Y/n]",
        ],
        "docker-done": ["Сервер Kinolune установлен и работает."],
        "service-done": ["Сервер Kinolune 0.1.0-alpha.5 установлен и работает."],
        "address": ["", "  На этом компьютере:    http://localhost:8487", "! На других устройствах: http://192.168.0.10:8487", "", f"! Код настройки: {CODE}"],
        "samba": ["New SMB password:", "Retype new SMB password:", "! Added user anna."],
        "media-title": "Адресная строка файлового менеджера",
        "installer": "Установка",
        "step": "Шаг {} из 7",
        "os-language": "Мова / Language / Язык",
        "os-disk": ["Диск для системы", "Выберите диск. Всё, что на нём есть, будет стёрто."],
        "os-admin": ["Администратор", "Имя пользователя", "Пароль", "Пароль ещё раз"],
        "os-confirm": ["Проверьте и подтвердите", "Чтобы начать, введите имя диска sda:"],
        "os-done": ["Kinolune OS установлена", "Перезагрузить", "Выключить"],
        "gb": "ГБ",
    },
    "uk": {
        "terminal": "Термінал",
        "folder": "Тека з фільмами",
        "win-menu": ["Відкрити", "Копіювати", "*Властивості"],
        "props": "Властивості",
        "win-sharing": ["Загальні", "v Спільний доступ", "*Дозволити спільний доступ…"],
        "win-who-title": "Кому відкрити теку",
        "win-who": ["v anna", "*Поділитися"],
        "win-net-title": "Мережа й Інтернет",
        "win-net": ["Загальнодоступна мережа", "v Приватна мережа"],
        "mac-title": "Системні параметри",
        "mac-sharing": ["Загальні", "Спільний доступ", "v Спільний доступ до файлів"],
        "mac-folder-title": "Спільний доступ до файлів",
        "mac-folder": ["- Спільні папки", "v Фільми", "*+"],
        "mac-options-title": "Параметри…",
        "mac-options": ["- Спільний доступ до файлів Windows", "v anna"],
        "nas-title": "NAS",
        "nas": ["Налаштування", "Файлові служби", "v SMB"],
        "router-title": "Роутер",
        "router": ["- USB · Спільний доступ до файлів · Samba", "v SMB", "anna · ••••••••"],
        "home": ("Комп’ютер із фільмами", "Роутер", "Телевізор"),
        "disk": ("Диск із фільмами", "Роутер", "Телевізор"),
        "one": "Одна домашня мережа",
        "boot-title": "Boot menu",
        "boot": ["SSD", "*UEFI: USB"],
        "docker-ask": [
            "Сервер Kinolune буде встановлено через Docker:",
            "  - контейнер kinolune-server, запускається разом із комп’ютером",
            "  - під’єднатися можна лише з домашньої мережі",
            "! Продовжити? [Y/n]",
        ],
        "service-ask": [
            "Сервер Kinolune буде встановлено як системну службу:",
            "  - під’єднатися можна лише з домашньої мережі",
            "! Продовжити? [Y/n]",
        ],
        "docker-done": ["Сервер Kinolune встановлено, він працює."],
        "service-done": ["Сервер Kinolune 0.1.0-alpha.5 встановлено, він працює."],
        "address": ["", "  На цьому комп’ютері:  http://localhost:8487", "! На інших пристроях:   http://192.168.0.10:8487", "", f"! Код налаштування: {CODE}"],
        "samba": ["New SMB password:", "Retype new SMB password:", "! Added user anna."],
        "media-title": "Адресний рядок файлового менеджера",
        "installer": "Встановлення",
        "step": "Крок {} з 7",
        "os-language": "Мова / Language / Язык",
        "os-disk": ["Диск для системи", "Виберіть диск. Усе, що на ньому є, буде стерто."],
        "os-admin": ["Адміністратор", "Ім'я користувача", "Пароль", "Пароль ще раз"],
        "os-confirm": ["Перевірте й підтвердьте", "Щоб почати, введіть ім'я диска sda:"],
        "os-done": ["Kinolune OS встановлено", "Перезавантажити", "Вимкнути"],
        "gb": "ГБ",
    },
}


def pictures(lang):
    t = T[lang]
    os_title = f"Kinolune OS · {t['installer']}"

    def installer(step, lines):
        return terminal(f"{os_title} · {t['step'].format(step)}" if step else os_title, lines)

    own = {"en": "> English", "ru": "> Русский", "uk": "> Українська"}[lang]
    names = ["Українська", "English", "Русский"]
    return {
        "win-menu": window(t["folder"], t["win-menu"]),
        "win-sharing": window(t["props"], t["win-sharing"]),
        "win-who": window(t["win-who-title"], t["win-who"]),
        "win-network": window(t["win-net-title"], t["win-net"]),
        "mac-sharing": window(t["mac-title"], t["mac-sharing"]),
        "mac-folder": window(t["mac-folder-title"], t["mac-folder"]),
        "mac-options": window(t["mac-options-title"], t["mac-options"]),
        "nas-smb": window(t["nas-title"], t["nas"]),
        "router-smb": window(t["router-title"], t["router"]),
        "home-network": devices(t["one"], (t["home"][0], "pc"), (t["home"][1], "router"), (t["home"][2], "tv")),
        "router-disk": devices(t["one"], (t["disk"][0], "disk"), (t["disk"][1], "router"), (t["disk"][2], "tv")),
        "terminal": terminal(t["terminal"], ["$"]),
        "docker-paste": terminal(t["terminal"], ["> " + DOCKER]),
        "service-paste": terminal(t["terminal"], ["> " + SERVICE]),
        "docker-ask": terminal(t["terminal"], t["docker-ask"]),
        "service-ask": terminal(t["terminal"], t["service-ask"]),
        "docker-done": terminal(t["terminal"], t["docker-done"] + t["address"]),
        "service-done": terminal(t["terminal"], t["service-done"] + t["address"]),
        "samba-password": terminal(t["terminal"], ['> sudo smbpasswd -a "$USER"'] + t["samba"]),
        "etcher": window("balenaEtcher", ["Flash from file", "Select target", "*Flash!"]),
        "boot-menu": window(t["boot-title"], t["boot"]),
        "os-language": installer(1, [t["os-language"], ""] + [("! > " if own == "> " + n else "    ") + n for n in names]),
        "os-disk": installer(2, [t["os-disk"][0], t["os-disk"][1], "", f"! >  SSD 500  500 {t['gb']}  /dev/sda"]),
        "os-admin": installer(
            5,
            [t["os-admin"][0], ""]
            + [f"{label:<20}[{value:<16}]" for label, value in zip(t["os-admin"][1:], ("admin", "************", "************"))],
        ),
        "os-confirm": installer(7, [t["os-confirm"][0], "", t["os-confirm"][1], "! > [sda              ]"]),
        "os-done": installer(None, [t["os-done"][0], "", "! > " + t["os-done"][1], "    " + t["os-done"][2]]),
        "media-address": window(t["media-title"], ["\\\\kinolune.local", "- Mac, Linux", "smb://kinolune.local"]),
    }


def main():
    check, bad = "--check" in sys.argv[1:], []
    for lang in LANGS:
        for name, body in pictures(lang).items():
            path = OUT / lang / f"{name}.svg"
            if check:
                if not path.exists() or path.read_text(encoding="utf-8") != body:
                    bad.append(str(path))
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(body, encoding="utf-8", newline="\n")
    if bad:
        sys.exit("run python3 -I tools/docs/step_pictures.py; differs: " + ", ".join(bad))


if __name__ == "__main__":
    main()
