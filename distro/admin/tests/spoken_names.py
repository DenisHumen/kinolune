#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""What a screen reader gets on every page of the web control (DIST-064), against its demo.

    ALPHA_ADMIN_DEMO=127.0.0.1:8790 go test ./internal/server -run TestDemoServer -timeout 0   # in distro/admin
    python3 tests/spoken_names.py http://127.0.0.1:8790

Everything that takes the focus has a name, a number is not glued to the word before it, headings skip no level,
the page is announced after the sign-in, Esc closes a menu from anywhere. Needs playwright and Chrome.
Exit code 1 when something is wrong."""

import re
import sys

from playwright.sync_api import sync_playwright

URL = sys.argv[1].rstrip("/") + "/"
PAGES = """home setup tasks library library/unknown library/folders library/devices library/trash library/m1001 apps
apps/immich catalog build people people/boris node node/load storage storage/drives storage/pool/media shares
shares/Media files files/home backups backups/restore services services/updates services/services services/access
services/notices services/settings network network/doors network/details""".split()

bad = []
with sync_playwright() as p:
    browser = p.chromium.launch(channel="chrome")
    context = browser.new_context(viewport={"width": 1400, "height": 900}, locale="en")
    page = context.new_page()
    page.goto(URL)
    page.evaluate("localStorage.setItem('kinolune-admin-lang', 'en')")
    page.reload()
    page.fill("input[autocomplete=username]", "anna")
    page.fill("input[type=password]", "correct horse")
    page.keyboard.press("Enter")
    page.get_by_test_id("find").wait_for()
    page.wait_for_timeout(1500)
    if not page.evaluate("document.getElementById('announce').textContent"):
        bad.append("sign-in: the page that opened is not announced")
    cdp = context.new_cdp_session(page)
    for path in PAGES:
        page.evaluate("h => { location.hash = '#/' + h; }", path)
        page.wait_for_timeout(1300)
        levels = []
        for node in cdp.send("Accessibility.getFullAXTree")["nodes"]:
            if node.get("ignored"):
                continue
            role = node.get("role", {}).get("value", "")
            name = node.get("name", {}).get("value", "").strip()
            props = {x["name"]: x["value"].get("value") for x in node.get("properties", [])}
            if role == "heading":
                levels.append(int(props.get("level", 0)))
            if role in ("RootWebArea", "main", "generic", "StaticText", "InlineTextBox"):
                continue
            if (props.get("focusable") or role in ("image", "img")) and not name:
                bad.append(f"{path}: {role} without a name")
        # "Updates1": Orca reads the text of a tab as it stands, without the gap the style draws.
        for text in page.evaluate("[...document.querySelectorAll('.tabs a, .chip')].map(x => x.textContent)"):
            if re.search(r"[^\W\d_]\d+$", text):
                bad.append(f"{path}: {text!r}: the number is glued to the word")
        if levels.count(1) != 1 or any(b > a + 1 for a, b in zip(levels, levels[1:])):
            bad.append(f"{path}: levels of headings {levels}")
    page.get_by_test_id("user-menu").click()
    page.wait_for_timeout(400)
    page.evaluate("document.activeElement.blur()")
    page.keyboard.press("Escape")
    page.wait_for_timeout(400)
    if page.locator(".menu:not(.leaving)").count():
        bad.append("menu: Esc does not close it when the focus is not in it")
    browser.close()

print("\n".join(dict.fromkeys(bad)) or f"{len(PAGES)} pages: fine")
sys.exit(1 if bad else 0)
