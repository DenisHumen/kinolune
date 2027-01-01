# SPDX-License-Identifier: MPL-2.0
"""Pictures of the server's page for the step-by-step guides (DOC-011); see steps.sh."""

import argparse
import base64
import re
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

p = argparse.ArgumentParser()
for name in ("url", "code", "out", "lang"):
    p.add_argument(f"--{name}", required=True)
a = p.parse_args()
out = Path(a.out)
out.mkdir(parents=True, exist_ok=True)

with sync_playwright() as pw:
    browser = pw.chromium.launch()
    # The warning about the certificate belongs to the browser and is not ours to show.
    page = browser.new_context(ignore_https_errors=True, locale=a.lang, viewport={"width": 680, "height": 480}).new_page()

    def shot(name: str) -> None:
        page.wait_for_timeout(600)
        png = page.screenshot(full_page=True)
        # Small files for a page that may be read over a slow line.
        webp = page.evaluate(
            """async (b64) => {
                const img = new Image();
                img.src = 'data:image/png;base64,' + b64;
                await img.decode();
                const c = document.createElement('canvas');
                c.width = img.width; c.height = img.height;
                c.getContext('2d').drawImage(img, 0, 0);
                return c.toDataURL('image/webp', 0.82).split(',')[1];
            }""",
            base64.b64encode(png).decode(),
        )
        (out / f"web-{name}.webp").write_bytes(base64.b64decode(webp))

    def sel(name: str):
        return page.locator(f'[data-test="{name}"]')

    page.goto(a.url)
    expect(sel("secure")).to_be_visible()
    shot("secure")
    sel("secure").click()
    page.wait_for_url(re.compile("^https://"))
    page.locator("input[name=code]").fill("ABCD-EFGH-JKLM-NPQR")
    page.locator("input[name=name]").fill("Anna")
    page.locator("input[name=password]").fill("a long home password")
    shot("account")
    page.locator("input[name=code]").fill(a.code)
    page.locator("button[type=submit]").click()
    page.locator(".folder").first.wait_for()
    for path in ("/home/anna", "/home/anna/Videos", "/home/anna/Videos/Films"):
        page.wait_for_timeout(300)
        row = page.locator(f'.folder[data-path="{path}"]')
        if row.count():
            row.click()
    expect(sel("choose")).to_be_visible()
    shot("folder")
    sel("choose").click()
    sel("finish-folders").click()
    expect(page.locator("svg.qr").first).to_be_visible()
    expect(page.locator('[data-test="scan"][data-state="done"]')).to_be_visible(timeout=60_000)
    shot("devices")
    browser.close()
