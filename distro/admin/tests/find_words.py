#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Words people type into "Find or do" (DIST-065), in three languages, against the demo of the web control.

    ALPHA_ADMIN_DEMO=127.0.0.1:8790 go test ./internal/server -run TestDemoServer -timeout 0   # in distro/admin
    python3 tests/find_words.py http://127.0.0.1:8790

Of every word one of the first four lines has to hold the text or lead to the address after it ('' = anything is
found). Needs playwright and Chrome. Exit code 1 when a word finds the wrong thing."""

import sys

from playwright.sync_api import sync_playwright

URL = sys.argv[1].rstrip("/") + "/"
# word → what one of the first four lines has to hold
WORDS = {
'ru': {'сломался диск': 'Замен', 'бэкап': 'backups', 'night': 'Night Harbour', 'тшпре': 'Night Harbour', 'ssh': 'services/access', 'вайфай': 'Wi-Fi', 'вай фай пароль': 'Wi-Fi', 'ибп': 'services/settings', 'бесперебойник': 'services/settings', 'часовой пояс': 'services/settings', 'почта': 'services/notices', 'тихие часы': 'services/notices', 'уведомления': 'services/notices', 'температура': '', 'память': 'node/load', 'нагрузка': 'node/load', 'откат': 'updates', 'обновление': 'updates', 'корзина': '', 'вернуть файл': 'backups/restore', 'удалил файл': '', 'добавить фильмы': '', 'не тот фильм': 'library/unknown', 'подключить телевизор': 'library/devices', 'выключить': 'Выключить', 'перезагрузить': 'Перезагруз', 'порт': 'network/doors', 'файлы': '#/files', 'мастер': '#/setup', 'заводские настройки': 'services/settings', 'журнал': '', 'задачи': '#/tasks', 'лампа': '', 'стереть диск': '', 'самба': '#/shares', 'иммич': 'Immich', 'вщслук': '', 'google': 'library/devices', 'аккаунт': '', 'вход через google': 'library/devices', 'язык описаний': ''},
'uk': {'зламався диск': 'Замін', 'резервна копія': 'копі', 'вайфай': 'Wi-Fi', 'дбж': 'services/settings', 'безперебійник': 'services/settings', 'часовий пояс': 'services/settings', 'пошта': 'services/notices', 'тихі години': 'services/notices', 'сповіщення': 'services/notices', 'пам’ять': 'node/load', 'навантаження': 'node/load', 'оновлення': 'updates', 'повернути файл': 'backups/restore', 'видалив': '', 'вимкнути': 'Вимкнути', 'перезавантажити': 'Перезавантаж', 'порт': 'network/doors', 'файли': '#/files', 'майстер': '#/setup', 'скинути': 'services/settings', 'завдання': '#/tasks', 'підключити телефон': '', 'увійти через google': 'library/devices', 'обліковий запис': '', 'мова описів': ''},
'en': {'broken disk': 'Replace', 'backup': 'backups', 'wifi': 'Wi-Fi', 'ups': 'services/settings', 'battery': 'services/settings', 'time zone': 'services/settings', 'email': 'services/notices', 'quiet hours': 'services/notices', 'notifications': 'services/notices', 'memory': 'node/load', 'rollback': '', 'update': 'updates', 'restore file': 'backups/restore', 'undelete': '', 'shut down': '', 'restart': '', 'port': 'network/doors', 'files': '#/files', 'setup': '#/setup', 'factory reset': 'services/settings', 'tasks': '#/tasks', 'connect phone': '', 'sign in with google': 'library/devices', 'account': '', 'language of descriptions': ''},
}
SHOWN = """[...document.querySelectorAll('.hits [role=option]')].slice(0, 4).map(x => x.textContent)"""
HREFS = """q => import('/static/js/find.js').then(m => m.search(q).flatMap(g => g[1]).slice(0, 4).map(x => x.href || ''))"""

bad = 0
with sync_playwright() as p:
    browser = p.chromium.launch(channel="chrome")
    for lang, words in WORDS.items():
        page = browser.new_context(viewport={"width": 1280, "height": 860}, locale=lang).new_page()
        errors = []
        page.on("pageerror", lambda e, to=errors: to.append(str(e)))
        page.goto(URL)
        page.evaluate("l => localStorage.setItem('kinolune-admin-lang', l)", lang)
        page.reload()
        page.fill("input[autocomplete=username]", "anna")
        page.fill("input[type=password]", "correct horse")
        page.keyboard.press("Enter")
        page.get_by_test_id("find").wait_for()
        page.wait_for_timeout(2500)
        page.keyboard.press("Control+k")
        box = page.get_by_test_id("find-input")
        for word, want in words.items():
            box.fill(word)
            page.wait_for_timeout(500)
            shown = page.evaluate(SHOWN)
            if not shown or not any(want in x for x in shown + page.evaluate(HREFS, word)):
                bad += 1
                print(f"{lang}: {word!r} finds {shown}, not {want!r}")
        for e in errors:
            bad += 1
            print(f"{lang}: {e}")
        print(f"{lang}: {len(words)} words")
    browser.close()
sys.exit(1 if bad else 0)
