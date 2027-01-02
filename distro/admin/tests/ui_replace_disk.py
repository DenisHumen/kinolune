# SPDX-License-Identifier: MPL-2.0
"""A disk of the mirror "tank" is gone: the person puts a new one in its place on the page (DIST-040).

Environment: UI_URL, UI_USER, UI_PASS, UI_OUT (folder for pictures). Exactly one disk is free.
"""

import os
import sys
import time

from playwright.sync_api import expect, sync_playwright

URL, USER, PASS = os.environ["UI_URL"], os.environ["UI_USER"], os.environ["UI_PASS"]
OUT = os.environ.get("UI_OUT", ".")
SLOW = 15 * 60 * 1000


def log(msg):
    print(f"[disk] {time.strftime('%H:%M:%S')} {msg}", flush=True)


def shot(page, name):
    page.screenshot(path=os.path.join(OUT, f"replace-{name}.png"))


def run(page):
    t = page.get_by_test_id
    page.goto(URL)
    t("login-user").fill(USER)
    t("login-password").fill(PASS)
    t("login-submit").click()
    expect(t("login-user")).to_have_count(0, timeout=60_000)
    page.goto(URL + "#/storage")
    swap = t("pool-replace-tank").first
    expect(swap).to_be_visible(timeout=SLOW)
    shot(page, "1-sick")
    swap.click()
    window = t("replace-wizard")
    # The only free disk is chosen already.
    window.get_by_test_id("admin-password").fill(PASS)
    expect(window.get_by_test_id("confirm")).to_be_enabled(timeout=60_000)
    shot(page, "2-window")
    window.get_by_test_id("confirm").click()
    expect(window).to_have_count(0, timeout=SLOW)
    log("the new disk takes its place")
    shot(page, "3-going")
    # The page says itself that nothing is left to do.
    expect(t("pool-replace-tank")).to_have_count(0, timeout=SLOW)
    shot(page, "4-whole")
    log("the storage is whole again")


with sync_playwright() as p:
    browser = p.chromium.launch()
    page = browser.new_page(viewport={"width": 1366, "height": 900}, locale="ru-RU", ignore_https_errors=True)
    try:
        run(page)
    except Exception as e:  # noqa: BLE001 - the picture says more than the trace
        shot(page, "99-failure")
        log(f"FAILED: {e}")
        sys.exit(1)
    finally:
        browser.close()
