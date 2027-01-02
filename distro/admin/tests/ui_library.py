# SPDX-License-Identifier: MPL-2.0
"""Browser scenario of tests/one-disk.sh: the library page with a real media server (DIST-048).

The film of ui_first_film.py is on the wall, opens, goes to the trash and comes back; the
language of descriptions is that of the person, and can be changed (BUG-771). With UI_POSTERS=1 (an image with a TMDB key) it has a poster (BUG-775).
Environment: as ui_first_film.py; UI_FILM_LANG when the system was not installed in Ukrainian.
"""

import os
import re
import sys
import time

from playwright.sync_api import expect, sync_playwright

URL = os.environ["UI_URL"]
OUT = os.environ.get("UI_OUT", ".")
# The language the system was installed in (tests/vm-install.sh: Ukrainian).
LANGUAGE = os.environ.get("UI_FILM_LANG") or "uk-UA"


def log(msg):
    print(f"[library] {time.strftime('%H:%M:%S')} {msg}", flush=True)


def shot(page, name):
    page.screenshot(path=os.path.join(OUT, f"library-{name}.png"))


def run(page):
    t = page.get_by_test_id
    page.goto(URL)
    t("login-user").fill(os.environ["UI_USER"])
    t("login-password").fill(os.environ["UI_PASS"])
    t("login-submit").click()
    expect(t("user-menu")).to_be_visible(timeout=60_000)

    page.goto(f"{URL}#/library")
    film = t("library-wall").locator("ul.wall a").first
    expect(film).to_be_visible(timeout=120_000)
    if os.environ.get("UI_POSTERS"):
        poster = film.locator("img").first
        expect(poster).to_be_visible(timeout=180_000)
        page.wait_for_function("(i) => i.complete && i.naturalWidth > 0", arg=poster.element_handle(), timeout=60_000)
        log("it has its poster")
    shot(page, "1-wall")
    film.click()
    expect(t("film")).to_be_visible()
    shot(page, "2-film")
    log("the film is on the wall and opens")

    t("film-remove").first.click()
    t("film-delete").get_by_test_id("confirm").click()
    page.wait_for_url(re.compile(r"#/library/?$"))
    page.goto(f"{URL}#/library/trash")
    back = page.locator('[data-testid^="trash-back-"]').first
    expect(back).to_be_visible(timeout=60_000)
    shot(page, "3-trash")
    back.click()
    expect(page.locator('[data-testid^="trash-back-"]')).to_have_count(0, timeout=60_000)
    page.goto(f"{URL}#/library")
    expect(t("library-wall").locator("ul.wall a").first).to_be_visible(timeout=180_000)
    log("deleted and brought back")

    other = "uk-UA" if LANGUAGE == "en-US" else "en-US"
    for now, to in ((LANGUAGE, other), (other, other)):
        t("library-language-open").click()
        choice = t("library-language").locator("select")
        expect(choice).to_have_value(now)
        choice.select_option(to)
        shot(page, f"4-language-{now}")
        t("library-language").get_by_test_id("confirm").click()
        expect(t("library-language")).to_have_count(0)
    log("the language was the person's and is another one now")

    page.goto(f"{URL}#/library/folders")
    expect(t("library-panel")).to_be_visible()
    shot(page, "5-folders")
    page.goto(f"{URL}#/library/devices")
    page.wait_for_timeout(1500)
    shot(page, "6-devices")
    bad = page.locator("main .alert.bad")
    if bad.count():
        raise AssertionError(bad.first.inner_text())


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_context(ignore_https_errors=True, locale="uk-UA", viewport={"width": 1366, "height": 900}).new_page()
        page.set_default_timeout(60_000)
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("requestfailed", lambda r: log(f"lost: {r.url} {r.failure}"))
        try:
            run(page)
            if errors:
                raise AssertionError(f"page errors: {errors}")
        except Exception:
            shot(page, "99-failure")
            raise


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa: BLE001 - report and fail
        log(f"FAILED: {e}")
        sys.exit(1)
