# SPDX-License-Identifier: MPL-2.0
"""The page when a part of it does not arrive (BUG-777): it loads again by itself, and says so
when that does not help.

    python3 tests/ui_boot.py http://127.0.0.1:PORT    (the demo server, cmd/alpha-admin-demo)
"""

import os
import sys

from playwright.sync_api import expect, sync_playwright

URL = sys.argv[1]
PART = "**/static/js/words.js"

with sync_playwright() as p:
    browser = p.chromium.launch(executable_path=os.environ.get("CHROME") or None)
    page = browser.new_context(locale="uk-UA").new_page()

    lost = []
    page.route(PART, lambda r: (lost.append(1), r.abort())[1] if not lost else r.continue_())
    page.goto(URL)
    expect(page.get_by_test_id("login-user")).to_be_visible(timeout=15_000)
    assert lost, "nothing was lost"
    print("lost once: loaded again by itself")

    page.unroute(PART)
    page.route(PART, lambda r: r.abort())
    page.goto(URL)
    expect(page.get_by_test_id("boot-failed")).to_contain_text("Сторінка завантажилася не повністю", timeout=15_000)
    if len(sys.argv) > 2:
        page.screenshot(path=sys.argv[2])
    page.unroute(PART)
    page.get_by_test_id("boot-failed").get_by_role("button").click()
    expect(page.get_by_test_id("login-user")).to_be_visible(timeout=15_000)
    print("lost for long: said so, and the button helps")
