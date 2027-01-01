# SPDX-License-Identifier: MPL-2.0
"""From an empty server to the first film (DIST-052), as a person does it in the browser.

Environment: UI_URL, UI_USER, UI_PASS, UI_FILM (a video file named as a film),
UI_MEDIA (https address of the media server), UI_OUT (folder for pictures), UI_ONE_DISK=1 (the storage is there already).
"""

import json
import os
import ssl
import sys
import time
import urllib.request

from playwright.sync_api import expect, sync_playwright

URL, USER, PASS = os.environ["UI_URL"], os.environ["UI_USER"], os.environ["UI_PASS"]
OUT = os.environ.get("UI_OUT", ".")
SLOW = 5 * 60 * 1000
began = time.monotonic()
presses = 0


def log(msg):
    print(f"[film] {time.monotonic() - began:6.1f} s, {presses} presses: {msg}", flush=True)


def press(where):
    global presses
    presses += 1
    where.click()


def shot(page, name):
    page.screenshot(path=os.path.join(OUT, f"first-{name}.png"))


def phone():
    """The sign-in of the app: the account of the system, at the media server."""
    ask = urllib.request.Request(
        os.environ["UI_MEDIA"] + "/api/v1/auth/login",
        json.dumps({"name": USER, "password": PASS}).encode(),
        {"Content-Type": "application/json"},
    )
    # The certificate of a server at home is its own.
    with urllib.request.urlopen(ask, context=ssl._create_unverified_context(), timeout=30) as r:
        assert json.load(r)["access_token"]


def storage(page):
    """Two empty disks become a storage. On one disk the installer has made it (DIST-077)."""
    t = page.get_by_test_id
    page.wait_for_url("**/#/setup/storage", timeout=60_000)
    shot(page, "1-storage")
    press(t("setup-do"))
    window = t("pool-wizard")
    expect(window.locator('[data-testid^="pool-disk-"]:checked')).to_have_count(2)
    for _ in range(2):
        expect(window.get_by_test_id("confirm")).to_be_enabled(timeout=60_000)
        press(window.get_by_test_id("confirm"))
    window.get_by_test_id("admin-password").fill(PASS)
    shot(page, "2-pool")
    press(window.get_by_test_id("confirm"))
    done = t("pool-done")
    expect(done).to_be_visible(timeout=SLOW)
    shot(page, "3-pool-done")
    press(done.locator(".barrow .btn").last)
    log("the storage is made")
    press(t("setup-next"))


def folder(page):
    t = page.get_by_test_id
    page.wait_for_url("**/#/setup/folder")
    press(t("setup-do"))
    t("folder-name").fill("Документи")
    press(t("folder-form").get_by_test_id("confirm"))
    done = t("folder-done")
    expect(done).to_be_visible(timeout=60_000)
    shot(page, "5b-folder")
    press(done.locator(".btn").last)
    press(t("setup-next"))
    log("the shared folder is made")


def run(page):
    t = page.get_by_test_id
    page.goto(URL)
    t("login-user").fill(USER)
    t("login-password").fill(PASS)
    press(t("login-submit"))
    press(t("setup-open"))
    log("signed in, the first step is open")

    if not os.environ.get("UI_ONE_DISK"):
        storage(page)
    page.wait_for_url("**/#/setup/films", timeout=60_000)
    expect(t("setup-do")).to_be_visible(timeout=60_000)
    shot(page, "4-films")
    with page.expect_file_chooser() as chosen:
        press(t("setup-do"))
    chosen.value.set_files(os.environ["UI_FILM"])
    expect(t("setup-next")).to_be_visible(timeout=SLOW)
    shot(page, "5-film-is-there")
    log("the film is in the library")

    # The folder was made with the storage, so the steps go on to the phone. A storage
    # of the installer has none yet: it is the next step.
    press(t("setup-next"))
    if os.environ.get("UI_ONE_DISK"):
        folder(page)
    page.wait_for_url("**/#/setup/phone")
    expect(page.locator(".qrs svg, .qrs img").first).to_be_visible(timeout=60_000)
    shot(page, "6-phone")
    phone()
    expect(t("setup-next")).to_be_visible(timeout=SLOW)
    press(t("setup-next"))
    page.wait_for_url("**/#/setup/done")
    shot(page, "7-done")
    log("a phone is signed in")
    press(t("setup-home"))
    page.wait_for_url("**/#/home")
    expect(t("first-steps")).to_have_count(0)
    page.wait_for_timeout(1500)
    shot(page, "8-home")
    log("all steps are done")


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_context(ignore_https_errors=True, locale="uk-UA", viewport={"width": 1366, "height": 900}).new_page()
        page.set_default_timeout(60_000)
        page.on("pageerror", lambda e: log(f"page error: {e}"))
        try:
            run(page)
        except Exception:
            shot(page, "99-failure")
            raise


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa: BLE001 - report and fail
        log(f"FAILED: {e}")
        sys.exit(1)
