# SPDX-License-Identifier: MPL-2.0
"""The first-run wizard of the server's web page in a real browser (SRV-026, SRV-014).

    python3 -I wizard.py --url http://<address>:8487 --code XXXX-… --media /path --out DIR

The server is fresh. The script does what a beginner does: opens the printed
http:// address, goes on to HTTPS, creates the account with the setup code,
picks two folders, watches the scan, «scans» the QR code with a phone, then
adds a person, records a Twitch channel and signs out and in. Every step is checked and leaves a
screenshot. --engine webkit|firefox|chromium.
"""

import argparse
import json
import re
import sys
import time
import urllib.parse
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

PASSWORD = "a long home password"


def twitch_section(page, texts: dict, url: str, shot) -> None:
    """The Twitch section over a made-up /api/v1/twitch."""
    code = {"user_code": "WXYZABCD", "verification_uri": "https://www.twitch.tv/activate?device-code=WXYZABCD", "expires_at_ms": 0}
    state = {"available": True, "unavailable_reason": None, "signed_in": False, "login": None, "pending_login": None,
             "login_error": "expired", "recording_allowed": False}
    rules: list[dict] = []

    def answer(route) -> None:
        method, path = route.request.method, urllib.parse.urlparse(route.request.url).path
        name = path.rsplit("/", 1)[-1]
        if path.endswith("/login"):
            state.update(pending_login=code, login_error=None)
            return route.fulfill(status=202, json=code)
        if path.endswith("/rules"):
            return route.fulfill(json=rules)
        if method == "PUT":
            if name == "nobody":
                return route.fulfill(status=404, json={"error": "no such Twitch channel"})
            rules.append({"user_id": "7002", "login": name, "display_name": "LunaForge"})
            return route.fulfill(json=rules[-1])
        if method == "DELETE":
            if "/rules/" in path:
                rules.clear()
            else:
                state.update(signed_in=False, login=None)
            return route.fulfill(status=204)
        return route.fulfill(json=state)

    api = re.compile(r"/api/v1/twitch(/|$)")
    page.route(api, answer)
    page.goto(url)
    box = page.locator('[data-test="twitch"]')
    expect(box).to_contain_text(texts["twitch.failed"])
    page.locator('[data-test="twitch-sign-in"]').click()
    expect(page.locator('[data-test="twitch-code"]')).to_have_text("WXYZABCD")
    expect(box.locator("a")).to_have_attribute("href", code["verification_uri"])
    shot("twitch-code")
    state.update(signed_in=True, login="denys_tv", pending_login=None, recording_allowed=True)
    expect(box).to_contain_text("denys_tv", timeout=10_000)
    expect(box).to_contain_text(texts["twitch.none"])
    channel = box.locator("input[name=channel]")
    for typed, words in (("a b", texts["twitch.badname"]), ("nobody", texts["twitch.notfound"].replace("{name}", "nobody"))):
        channel.fill(typed)
        box.locator("button[type=submit]").click()
        expect(box.locator("[role=alert]")).to_have_text(words)
    channel.fill("https://www.twitch.tv/LunaForge")
    box.locator("button[type=submit]").click()
    expect(box.locator('[data-channel="lunaforge"]')).to_contain_text("LunaForge")
    # What is being typed survives the page's own updates.
    channel.fill("half")
    page.wait_for_timeout(3_500)
    expect(channel).to_have_value("half")
    shot("twitch-channels")
    page.once("dialog", lambda d: d.accept())
    box.locator('[data-channel="lunaforge"] button').click()
    expect(box.locator('[data-channel="lunaforge"]')).to_have_count(0)
    page.unroute(api)


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--url", required=True)
    p.add_argument("--code", required=True)
    p.add_argument("--media", required=True, help="folder with Films, Series and Music on the server")
    p.add_argument("--computer", help="end of its path on the computer, when the container names it otherwise (SRV-033)")
    p.add_argument("--out", required=True)
    p.add_argument("--lang", default="ru")
    p.add_argument("--engine", default="chromium")
    a = p.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    texts = {}
    problems: list[str] = []
    leaks: list[str] = []
    started = time.monotonic()

    with sync_playwright() as pw:
        browser = getattr(pw, a.engine).launch()
        # ignore_https_errors stands for «Advanced → Proceed» in the warning.
        desk = browser.new_context(ignore_https_errors=True, locale=a.lang, viewport={"width": 1280, "height": 900})
        page = desk.new_page()

        def watch(pg) -> None:
            pg.on("pageerror", lambda e: problems.append(f"script error: {e}"))
            pg.on("console", lambda m: problems.append(f"console: {m.text}") if "Content Security Policy" in m.text else None)
            pg.on("request", lambda r: leaks.append(r.url) if any(
                s in urllib.parse.unquote(r.url) for s in (a.code, PASSWORD, "v4.public")) else None)

        watch(page)
        shots = [0]

        def shot(name: str, pg=page) -> None:
            shots[0] += 1
            # WebKit's screenshot adds a style of its own, which our CSP refuses.
            before = len(problems)
            pg.screenshot(path=out / f"{shots[0]:02d}-{name}.png", full_page=True)
            problems[before:] = [x for x in problems[before:] if "Content Security Policy" not in x]
            wide = pg.evaluate("document.documentElement.scrollWidth - document.documentElement.clientWidth")
            assert wide <= 0, f"{name}: the page is {wide}px wider than the window"

        page.goto(a.url)

        def sel(name: str, pg=page):
            return pg.locator(f'[data-test="{name}"]')

        # 1. The printed address explains the warning and leads to HTTPS.
        expect(sel("secure")).to_be_visible()
        shot("secure")
        texts = json.loads(page.evaluate("fetch('/web/i18n/%s.json').then(r => r.text())" % a.lang))
        refused = page.evaluate("fetch('/api/v1/auth/login', {method: 'POST', body: '{}'}).then(r => r.status)")
        assert refused == 403, f"a sign-in over plain HTTP: {refused}"
        sel("secure").click()
        page.wait_for_url(re.compile("^https://"))

        # 2. The account: a wrong code first.
        expect(page.locator("h1")).to_have_text(texts["account.title"])
        shot("account")
        page.locator("input[name=code]").press_sequentially("aaaabbbbccccdddd")
        assert page.locator("input[name=code]").input_value() == "AAAA-BBBB-CCCC-DDDD"
        page.locator("input[name=name]").fill("Anna")
        page.locator("input[name=password]").fill(PASSWORD)
        page.locator("button[type=submit]").click()
        expect(page.locator("[role=alert]")).to_have_text(texts["account.badcode"])
        shot("account-wrong-code")
        page.locator("input[name=code]").fill(a.code)
        page.locator("button[type=submit]").click()

        # 3. Folders: browse to two of them; a reload does not lose the way.
        expect(page.locator("h1")).to_have_text(texts["folders.title"])
        page.reload()
        expect(page.locator("h1")).to_have_text(texts["folders.title"])
        expect(page.locator(".folder").first).to_be_visible()
        shot("folders")

        def at_folder(path: str) -> None:
            if not a.computer:
                return expect(sel("where")).to_have_text(path)
            # The end of the path is enough: a disk mounted deeper than `/`
            # tells the container no more than that.
            before, after = texts["folders.real"].split("{path}")
            end = a.computer + path[len(a.media):] if path.startswith(a.media) else ""
            name = re.escape(f"{path} · {before}") + "/.*" + re.escape(end + after) + "$"
            expect(sel("where")).to_have_text(re.compile(name if end else re.escape(path)))

        def into(path: str) -> None:
            page.locator(f'.folder[data-path="{path}"]').click()
            at_folder(path)

        tops = [f.get_attribute("data-path") for f in page.locator(".folder").all()]
        at = max((t for t in tops if a.media == t or a.media.startswith(t.rstrip("/") + "/")), key=len)
        into(at)
        for part in [x for x in a.media[len(at):].split("/") if x]:
            at = f"{at.rstrip('/')}/{part}"
            into(at)
        # SRV-028: a closed folder says so, with the command, and is not taken.
        lock = page.locator(f'.folder[data-path="{a.media}/Private"]')
        expect(lock).to_contain_text(texts["folders.closed"])
        lock.focus()
        page.keyboard.press("Enter")
        expect(sel("closed")).to_have_text(texts["folders.unreadable"])
        expect(sel("open-command")).to_have_text(f"sudo setfacl -m u:10001:rx '{a.media}/Private'")
        expect(sel("closed")).to_have_attribute("role", "status")
        expect(sel("choose")).to_be_hidden()
        expect(sel("again")).to_be_focused()
        shot("folder-closed")
        page.keyboard.press("Enter")
        expect(sel("closed")).to_have_text(texts["folders.unreadable"])
        expect(sel("again")).to_be_focused()
        sel("up").press("Enter")
        at_folder(a.media)
        expect(lock).to_be_focused()
        expect(sel("closed")).to_be_empty()
        for name in ("Films", "Music"):
            into(f"{a.media}/{name}")
            sel("choose").click()
            expect(page.locator(f'[data-chosen="{a.media}/{name}"]')).to_be_visible()
            sel("up").click()
            at_folder(a.media)
        assert page.locator(f'[data-chosen="{a.media}/Music"] select').input_value() == "music"
        shot("folders-chosen")
        sel("finish-folders").click()

        # 4. Devices: the QR code, the scan; a phone opens the page.
        expect(page.locator("h1")).to_have_text(texts["link.title"])
        expect(page.locator("svg.qr")).to_be_visible()
        expect(page.locator('[data-test="scan"][data-state="done"]')).to_be_visible(timeout=60_000)
        address = sel("address").inner_text().strip()
        shot("devices")
        phone = browser.new_context(locale=a.lang, viewport={"width": 390, "height": 844}, device_scale_factor=2)
        mobile = phone.new_page()
        watch(mobile)
        mobile.goto(f"http://{address}/app")
        link = sel("open-app", mobile)
        expect(link).to_be_visible()
        target = urllib.parse.urlparse(link.get_attribute("href"))
        query = urllib.parse.parse_qs(target.query)
        assert target.scheme == "kinolune" and query["address"] == [address] and query["server"][0], target
        shot("phone", mobile)
        expect(page.locator('[data-test="network"] .status.ok')).to_be_visible(timeout=15_000)
        shot("devices-seen")
        # The notice about the count of installs (SUB-030): on by default, the choice is kept.
        count = page.locator('[data-test="install-count"]')
        expect(count).to_contain_text(texts["count.text"])
        expect(count.locator("input")).to_be_checked()
        count.locator("input").uncheck()
        sel("finish").click()

        # 5. The page afterwards: what was found, one more person.
        expect(page.locator("h1")).to_have_text(texts["home.title"])
        expect(page.locator('[data-library="Films"]')).to_contain_text("3")
        expect(sel("library-closed")).to_have_text(texts["library.closed.text"].replace("{path}", f"{a.media}/Films/Attic"))
        expect(page.locator('[data-library="Films"] [data-test="open-command"]')).to_contain_text("setfacl")
        # Answered in the wizard: the switch as it was left, and nothing to confirm.
        expect(count.locator("input")).not_to_be_checked()
        expect(sel("install-count-ok")).to_have_count(0)
        count.locator("input").check()
        expect(count.locator("input")).to_be_enabled()
        # The nightly update (SRV-035): what the timer wrote, and the switch.
        night = sel("night-update")
        expect(sel("night-said")).to_contain_text("9.9.9")
        night.locator("input").uncheck()
        expect(sel("night-said")).to_have_text(texts["night.off"])
        page.reload()
        expect(night.locator("input")).not_to_be_checked()
        night.locator("input").check()
        expect(sel("night-said")).to_contain_text("9.9.9")
        sel("add-person").click()
        page.locator("input[name=person]").fill("Max")
        page.locator("form input[name=password]").fill("another home password")
        page.locator("form button[type=submit]").click()
        expect(page.locator('[data-user="Max"]')).to_be_visible()
        shot("home")
        sel("add-folder").click()
        into(tops[0])
        expect(sel("choose")).to_be_visible()
        page.goto(a.url.replace("http://", "https://"))
        expect(page.locator("h1")).to_have_text(texts["home.title"])

        # The trash (SRV-030): deleted in the app, seen here; one film comes
        # back, the other goes for good.
        expect(sel("trash")).to_be_hidden()
        gone = page.evaluate('''async ([name, password]) => {
            const send = async (method, path, body, token) => {
                const headers = {'Content-Type': 'application/json', ...(token && {Authorization: `Bearer ${token}`})};
                const r = await fetch(path, {method, headers, body: body && JSON.stringify(body)});
                return [r.status, await r.json()];
            };
            const [, s] = await send('POST', '/api/v1/auth/login', {name, password});
            const token = (s.tokens ?? s).access_token;
            const [, films] = await send('GET', '/api/v1/items?kind=movie&limit=50', undefined, token);
            return (await send('POST', '/api/v1/deletions', {items: films.items.map((i) => i.id)}, token))[0];
        }''', ["Anna", PASSWORD])
        assert gone == 200, f"deleting two films: {gone}"
        page.reload()
        lost = sel("trash").locator("[data-trash]")
        expect(lost).to_have_count(2)
        expect(sel("trash")).to_contain_text("30")
        shot("trash")
        back = sel("trash").locator('[data-trash^="Paper"]')
        back.locator('[data-test="trash-restore"]').click()
        expect(back).to_have_count(0)
        page.once("dialog", lambda d: d.accept())
        lost.first.locator('[data-test="trash-delete"]').click()
        expect(sel("trash")).to_be_hidden()
        expect(page.locator('[data-library="Films"]')).to_contain_text("2", timeout=30_000)

        # Twitch (SRV-016): this server has no application id and says so; with
        # one (answers made up here) — the code, then the channels.
        expect(sel("twitch")).to_contain_text(texts["twitch.noid"])
        twitch_section(page, texts, a.url.replace("http://", "https://"), shot)

        # 6. Signed out: the password is asked; a member does not manage.
        sel("sign-out").click()
        expect(page.locator("h1")).to_have_text(texts["signin.title"])
        for name, password, words in (("Anna", "not the password", "signin.wrong"), ("Max", "another home password", "signin.member")):
            page.locator("input[name=name]").fill(name)
            page.locator("input[name=password]").fill(password)
            page.locator("button[type=submit]").click()
            expect(page.locator("[role=alert]")).to_have_text(texts[words])
        shot("sign-in")
        page.locator("input[name=name]").fill("anna")
        page.locator("input[name=password]").fill(PASSWORD)
        page.locator("button[type=submit]").click()
        expect(page.locator("h1")).to_have_text(texts["home.title"])

        # 7. Every language on a phone: nothing is cut off.
        for lang in ("uk", "en", "ru"):
            ctx = browser.new_context(ignore_https_errors=True, locale=lang, viewport={"width": 390, "height": 844}, device_scale_factor=2)
            pg = ctx.new_page()
            watch(pg)
            pg.goto(a.url)
            expect(sel("secure", pg)).to_be_visible()
            shot(f"{lang}-secure-phone", pg)
            sel("secure", pg).click()
            pg.locator("input[name=name]").fill("Anna")
            pg.locator("input[name=password]").fill(PASSWORD)
            pg.locator("button[type=submit]").click()
            expect(pg.locator("[data-library]").first).to_be_visible()
            expect(pg.locator("svg.qr")).to_be_visible()
            shot(f"{lang}-home-phone", pg)
            ctx.close()
        browser.close()

    assert not problems, problems
    assert not leaks, f"a secret in an address: {leaks}"
    print(f"OK: the wizard in {a.engine}/{a.lang}, {shots[0]} screenshots, {time.monotonic() - started:.0f} s of clicking")


if __name__ == "__main__":
    sys.exit(main())
