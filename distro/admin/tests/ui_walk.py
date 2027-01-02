# SPDX-License-Identifier: MPL-2.0
"""Every page of the web control, by its own links, against a real server (DIST-040).

    UI_URL=https://… UI_USER=… UI_PASS=… UI_OUT=pictures python3 ui_walk.py

Goes from the first page to whatever is linked, in each language on a computer, then on a phone.
A page is bad when it does not end loading, throws, asks the server something it refuses, shows
an error, is wider than the screen, or shows a key, "undefined" or a sentence of another language.
It only looks: nothing is pressed but links. CHROME=path takes another browser,
UI_BROWSER=firefox or webkit (Safari) another engine.

UI_PRESS=1, for the demo server only (ALPHA_ADMIN_DEMO): on every page it also presses each
button and each item of each menu, and judges what opens in the same way.
"""

import json
import os
import re
import sys
from collections import deque
from urllib.parse import unquote

from playwright.sync_api import Error, expect, sync_playwright

URL = os.environ["UI_URL"].rstrip("/") + "/"
OUT = os.path.join(os.environ.get("UI_OUT", "."), "walk")
LANGS = os.environ.get("UI_LANGS", "uk,ru,en").split(",")
ENGINE = os.environ.get("UI_BROWSER", "chromium")
LIMIT = int(os.environ.get("UI_LIMIT", "150"))
# Pages of one sort: a few tell as much as all of them.
MANY = re.compile(r"^#/(catalog|backups/versions|services|files|shares/[^/]+/files|library)/[^/]+")
EACH = 6

READ = r"""(words) => {
  const all = [];
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) {
    const n = walk.currentNode;
    const s = n.textContent.replace(/\s+/g, ' ').trim();
    if (s && n.parentElement.checkVisibility() && !n.parentElement.closest('pre, code, textarea, select, script, style')) all.push(s);
  }
  for (const e of document.querySelectorAll('[aria-label], [title], [placeholder]')) {
    if (e.checkVisibility()) for (const a of ['aria-label', 'title', 'placeholder']) if (e.getAttribute(a)) all.push(e.getAttribute(a));
  }
  const keys = new Set(words.keys); const foreign = new Set(words.foreign);
  const main = document.querySelector('main');
  const wide = [...document.querySelectorAll('main *')].filter((e) => e.checkVisibility() && e.getBoundingClientRect().right > innerWidth + 1 && !e.closest('[class*=scroll], .tblwrap, .tabs, nav, pre, svg'))
    .slice(0, 3).map((e) => `${e.localName}.${e.className}`);
  return {
    links: [...document.querySelectorAll('a[href^="#/"]')].map((a) => a.getAttribute('href')),
    keys: all.filter((s) => s.split(/[\s,:]+/).some((w) => keys.has(w) && w.includes('.'))),
    broken: all.filter((s) => /\b(undefined|NaN|null)\b|\[object|Invalid Date|\{[a-z]+\}/.test(s)),
    foreign: all.filter((s) => foreign.has(s)),
    alerts: [...document.querySelectorAll('main .alert.bad, main .failed')].filter((e) => e.checkVisibility()).map((e) => e.innerText.replace(/\s+/g, ' ').slice(0, 200)),
    wide: document.documentElement.scrollWidth > innerWidth + 1 ? wide : [],
    title: document.title, head: document.querySelector('main h1')?.innerText || '', empty: !main || main.innerText.trim().length < 3,
  };
}"""


def words(page, lang):
    """The keys, and the sentences that only another language has."""
    have = {x: page.evaluate("(l) => fetch(`/static/i18n/${l}.json`).then((r) => r.json())", x) for x in ("en", "ru", "uk")}
    mine = set(have[lang].values())
    foreign = {s for x, d in have.items() if x != lang for s in d.values() if isinstance(s, str) and len(s) > 7 and " " in s and "{" not in s and s not in mine}
    return {"keys": list(have["en"]), "foreign": sorted(foreign)}


class Walk:
    def __init__(self, browser, lang, size, phone):
        self.name = f"{lang}-{'phone' if phone else 'computer'}"
        self.ctx = browser.new_context(ignore_https_errors=True, locale={"uk": "uk-UA", "ru": "ru-RU", "en": "en-GB"}[lang],
                                       viewport={"width": size[0], "height": size[1]}, has_touch=phone, **({} if ENGINE == "firefox" else {"is_mobile": phone}))
        self.ctx.add_init_script(f"localStorage.setItem('kinolune-admin-lang', '{lang}')")
        self.page = self.ctx.new_page()
        self.page.set_default_timeout(30_000)
        self.heard = []
        self.page.on("pageerror", lambda e: self.heard.append(f"throws: {e}"))
        self.page.on("console", lambda m: self.heard.append("console: " + m.text.split("\n    at ")[0]) if m.type == "error" and "Failed to load resource" not in m.text else None)
        self.page.on("response", lambda r: self.heard.append(f"{r.status} {r.request.method} {r.url.split('/', 3)[-1]}") if r.status >= 400 else None)
        # Aborted: the page was left. Changed: a container started or stopped on the computer of the test.
        self.page.on("requestfailed", lambda r: self.heard.append(f"lost: {r.url} {r.failure}") if not re.search("ERR_ABORTED|ERR_NETWORK_CHANGED|NS_BINDING_ABORTED|cancelled|Load request cancelled", str(r.failure)) else None)
        self.lang, self.bad, self.seen = lang, {}, []

    def sign_in(self):
        self.page.goto(URL)
        t = self.page.get_by_test_id
        t("login-user").fill(os.environ["UI_USER"])
        t("login-password").fill(os.environ["UI_PASS"])
        t("login-submit").click()
        t("login-user").wait_for(state="detached", timeout=60_000)
        self.heard.clear()  # 401 before the sign-in is right
        self.words = words(self.page, self.lang)

    def look(self, href):
        """One page: what is wrong with it, and where it leads."""
        p = self.page
        self.heard.clear()
        p.evaluate("(h) => { location.hash = h; }", href)
        p.wait_for_timeout(250)
        wrong = []
        try:
            # Not wait_for_function: the page forbids eval.
            expect(p.locator("main .ghosts:visible")).to_have_count(0, timeout=20_000)
        except AssertionError:
            wrong.append("does not end loading")
        p.wait_for_timeout(400)
        r = p.evaluate(READ, self.words)
        wrong += sorted(set(self.heard))
        wrong += ["empty"] if r["empty"] else []
        wrong += ["signed out"] if p.get_by_test_id("login-user").count() else []
        for k in ("keys", "broken", "foreign", "alerts", "wide"):
            wrong += [f"{k}: {x[:160]}" for x in dict.fromkeys(r[k])]
        self.seen.append((href, r["head"]))
        name = re.sub(r"[^\w.-]+", "_", unquote(href[2:]))[:80]
        p.screenshot(path=os.path.join(OUT, f"walk-{self.name}-{name}.png"), full_page=True)
        if wrong:
            self.bad[href] = wrong
        return r["links"]

    def go(self, start):
        queue, known, sorts = deque(start), set(start), {}
        while queue and len(self.seen) < LIMIT:
            for link in self.look(queue.popleft()):
                link = link.split("?")[0]
                sort = MANY.match(link)
                if link in known or sort and sorts.get(sort[1], 0) >= EACH:
                    continue
                if sort:
                    sorts[sort[1]] = sorts.get(sort[1], 0) + 1
                known.add(link)
                queue.append(link)
        return list(known)


    def press(self, pages):
        """Every button of every page, each time on a page opened anew."""
        p = self.page
        done = set()
        BUTTONS = "main button:visible:not([disabled]):not([role=tab]), header button:visible"
        LAYER = "[role=menu]:visible, [role=dialog]:visible, dialog:visible"

        def fresh(href):
            p.goto("about:blank")
            p.goto(URL + href)
            expect(p.locator("main .ghosts:visible")).to_have_count(0, timeout=20_000)
            p.wait_for_timeout(200)
            self.heard.clear()

        def click(loc):
            """Its words, or None when it is known or cannot be pressed."""
            what = loc.get_attribute("data-testid") or loc.get_attribute("aria-label") or loc.inner_text()
            try:
                loc.click(timeout=3_000)
            except Error:
                return what, False
            p.wait_for_timeout(500)
            return what, True

        def judge(way):
            r = p.evaluate(READ, self.words)
            wrong = sorted(set(self.heard)) + [f"{k}: {x[:160]}" for k in ("keys", "broken", "foreign", "alerts", "wide") for x in dict.fromkeys(r[k])]
            if p.locator(LAYER).count():
                name = re.sub(r"[^\w.-]+", "_", unquote(" ".join(way)))[:120]
                p.screenshot(path=os.path.join(OUT, f"press-{self.name}-{name}.png"))
            if wrong:
                self.bad[" > ".join(way)] = wrong
                print(unquote(" > ".join(way)), *wrong, sep="\n  ", flush=True)

        for href in pages:
            fresh(href)
            names = p.locator(BUTTONS).evaluate_all("(l) => l.map((b) => b.dataset.testid || b.getAttribute('aria-label') || b.innerText)")
            for i, name in enumerate(names):
                sig = (href.split("/")[1], name)
                if sig in done:
                    continue
                done.add(sig)
                fresh(href)
                if i >= p.locator(BUTTONS).count():
                    continue
                one = p.locator(BUTTONS).nth(i)
                what, ok = click(one)
                if not ok:
                    continue
                judge([href, what])
                items = p.locator("[role=menuitem]:visible, [role=menuitemcheckbox]:visible")
                for j, text in enumerate(items.all_inner_texts()):
                    word = text.split("\n")[0]
                    if (sig[0], "menu", word) in done:
                        continue
                    done.add((sig[0], "menu", word))
                    fresh(href)
                    click(p.locator(BUTTONS).nth(i))
                    if j >= items.count():
                        break
                    what2, ok = click(items.nth(j))
                    if ok:
                        judge([href, what, what2])
        return len(done)


def main():
    os.makedirs(OUT, exist_ok=True)
    total = 0
    with sync_playwright() as p:
        browser = getattr(p, ENGINE).launch(executable_path=os.environ.get("CHROME") or None)
        for lang, size, phone in [(x, (1366, 900), False) for x in LANGS] + [(LANGS[0], (390, 844), True)]:
            w = Walk(browser, lang, size, phone)
            w.sign_in()
            w.go(["#/home", "#/setup", "#/tasks", "#/catalog", "#/build"] + (["#/all"] if phone else []))
            pressed = w.press([h for h, _ in w.seen]) if os.environ.get("UI_PRESS") else 0
            print(f"== {w.name}: {len(w.seen)} pages{f', {pressed} buttons' if pressed else ''}, {len(w.bad)} with something wrong", flush=True)
            for href, wrong in w.bad.items():
                print(f"{unquote(href)}\n  " + "\n  ".join(wrong), flush=True)
            total += len(w.bad)
            with open(os.path.join(OUT, f"walk-{w.name}.json"), "w", encoding="utf-8") as f:
                json.dump({"pages": w.seen, "bad": w.bad}, f, ensure_ascii=False, indent=1)
            w.ctx.close()
        browser.close()
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main())
