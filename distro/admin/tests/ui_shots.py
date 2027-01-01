# SPDX-License-Identifier: MPL-2.0
"""Pictures of the web control on the demo, and a check of every page on the way:
errors of the console, sideways scroll, text under 4.5:1, targets under 44 px on a phone,
strings without a translation, an address that leads nowhere.

    ALPHA_ADMIN_DEMO=127.0.0.1:8801 ALPHA_ADMIN_DEMO_STATIC=$PWD/internal/webui/static \\
        go test ./internal/server -run TestDemoServer -timeout 0 &
    python3 tests/ui_shots.py http://127.0.0.1:8801 <out dir> [name | name* | group:] ...

Shots are in shots/<group>.json, a list of
    {"name": "pool", "to": "#/storage/pool/media", "size": "desktop", "lang": "ru", "do": [...]}
size: desktop 1440x900 (also without it), mid 1180x820, tablet 820x1100, phone 390x844, or [w, h].
do, one after another: a CSS selector is clicked; "right:<selector>" is a right click;
"fill:<selector>=<text>"; "key:<Key>"; "type:<text>"; "wait:<ms>"; "hover:<selector>"; "full" takes the whole page.
"signed": false is the page of the sign-in, "user": "boris" somebody who is no administrator.
"answers": {"/api/v1/media/devices": {...}} is what the page hears instead of the server; a number is the
status of a failure, null is no answer at all. --all-langs takes each shot in ru, en and uk.
"""
import glob
import io
import json
import os
import sys
from urllib.parse import urlsplit

from PIL import Image
from playwright.sync_api import sync_playwright

HERE = os.path.dirname(os.path.abspath(__file__))
SIZES = {"desktop": (1440, 900), "mid": (1180, 820), "tablet": (820, 1100), "phone": (390, 844)}
KINDS = ("key", "type", "right", "fill", "wait", "hover")

# Visible pieces of text with their colour and place.
TEXT = """() => {
  const out = [], walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const top = document.querySelector('dialog[open]') || document.querySelector('.menu');
  const c = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
  while (walk.nextNode()) {
    const n = walk.currentNode, e = n.parentElement;
    if (!n.data.trim() || e.closest('.vh, [hidden], .skip, svg, script, option, details:not([open]) > :not(summary)') || (top && !top.contains(e))) continue;
    if (e.closest(':disabled, [aria-disabled="true"]')) continue;
    const r = document.createRange(); r.selectNodeContents(n);
    const w = r.getBoundingClientRect(), v = e.getBoundingClientRect(); // a cut name ends with its element
    const b = new DOMRect(Math.max(w.x, v.x), w.y, Math.min(w.right, v.right) - Math.max(w.x, v.x), w.height);
    if (b.width < 2 || b.top < 0 || b.bottom > innerHeight || b.left < 0 || b.right > innerWidth) continue;
    const box = e.closest('.dialog-body')?.getBoundingClientRect(); // scrolled away under the buttons of a window
    if (box && (b.top < box.top || b.bottom > box.bottom)) continue;
    const at = document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2);
    if (!at || !(at.contains(e) || e.contains(at))) continue;
    c.clearRect(0, 0, 1, 1); c.fillStyle = getComputedStyle(e).color; c.fillRect(0, 0, 1, 1);
    out.push([n.data.trim().slice(0, 30), [...c.getImageData(0, 0, 1, 1).data], b.x, b.y, b.width, b.height]);
  }
  return out;
}"""
SMALL = """() => [...document.querySelectorAll('a, button, input, select, textarea, summary')]
  .filter((e) => e.offsetParent && !e.closest('.skip, .vh') && getComputedStyle(e).pointerEvents !== 'none')
  .map((e) => {
    const r = (e.closest('label') || (e.matches('input') && e.closest('.switch, .setting, .tog')) || e).getBoundingClientRect(), a = getComputedStyle(e, '::after');
    const wide = a.position === 'absolute' && a.content !== 'none';
    return [(e.ariaLabel || e.textContent || e.id).trim().slice(0, 26), Math.round(r.width), Math.round(r.height), wide];
  }).filter((x) => !x[3] && x[1] && (x[2] < 44 || x[1] < 44)).map((x) => x.slice(0, 3))"""
# A key shown in place of its string, and values that code printed by mistake.
RAW = r"""() => (document.body.innerText.match(/\b(?:undefined|NaN|\[object \w+\])|(?:^|\s)[a-z]{2,}(?:\.[a-z_]{2,})+(?=\s|$)/gm) || []).map((x) => x.trim())
  .filter((x) => !/\.(service|socket|timer|lan|local|txt|json|example|yaml|xlsx|odt|jpg|net|com|org|sh)$|^immich\.app$/.test(x))"""


def lum(c):
    r, g, b = [(v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4) for v in (x / 255 for x in c[:3])]
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def low_contrast(page):
    texts = page.evaluate(TEXT)
    page.evaluate("""() => { const s = new CSSStyleSheet();
      s.replaceSync('* { color: transparent !important; text-decoration-color: transparent !important; }');
      document.adoptedStyleSheets = [s]; }""")
    page.wait_for_timeout(250)
    im = Image.open(io.BytesIO(page.screenshot())).convert("RGB")
    k = im.width / page.viewport_size["width"]
    low = []
    for name, color, x, y, w, h in texts:
        box = im.crop((int(x * k), int(y * k), int((x + w) * k) + 1, int((y + h) * k) + 1)).resize((16, 4))
        px = [box.getpixel((i, j)) for i in range(16) for j in range(4)]
        bg = (max if lum(color) > 0.2 else min)(px, key=lum)
        a, d = sorted((lum(color), lum(bg)), reverse=True)
        ratio = (a + 0.05) / (d + 0.05)
        if ratio < 4.5:
            low.append((name, round(ratio, 2)))
    return low


def step(page, s):
    kind, sep, what = s.partition(":")
    if kind not in KINDS or not sep:
        kind, what = "click", s
    loc = lambda sel: page.locator(sel).locator("visible=true").first
    if kind == "key":
        page.keyboard.press(what)
    elif kind == "type":
        page.keyboard.type(what)
    elif kind == "wait":
        page.wait_for_timeout(int(what))
    elif kind == "right":
        loc(what).click(button="right")
    elif kind == "hover":
        loc(what).hover()
    elif kind == "fill":
        sel, _, text = what.rpartition("=")
        loc(sel).fill(text)
    else:
        loc(what).click()
    page.wait_for_timeout(150)


def instead(say):
    """A handler that answers with `say` and not with the server."""
    def handle(route):
        if say is None:
            route.abort()
        elif isinstance(say, int):
            route.fulfill(status=say, json={"error": "internal", "message": "broken"})
        else:
            route.fulfill(json=say)
    return handle


def shoot(browser, url, out, shot, lang, state):
    size = shot.get("size", "desktop")
    w, h = SIZES[size] if isinstance(size, str) else size
    phone = w < 600
    notes = []
    ctx = browser.new_context(viewport={"width": w, "height": h}, device_scale_factor=2 if phone else 1,
                              is_mobile=phone, has_touch=phone, storage_state=state[shot.get("user", "anna")] if shot.get("signed", True) else None)
    ctx.add_init_script(f"localStorage.setItem('kinolune-admin-lang', {json.dumps(lang)})")
    page = ctx.new_page()
    for path, say in shot.get("answers", {}).items():
        page.route(lambda u, path=path: urlsplit(u).path == path, instead(say))
    page.set_default_timeout(4000)
    page.on("console", lambda m: notes.append(m.text[:200]) if m.type == "error" and "Failed to load resource" not in m.text else None)
    page.on("pageerror", lambda e: notes.append(f"ERROR {e}"))
    page.goto(url + "/" + shot.get("to", ""))
    page.wait_for_timeout(1100)
    full = False
    for s in shot.get("do", []):
        if s == "full":
            full = True
            continue
        try:
            step(page, s)
        except Exception as e:  # noqa: BLE001 - the note says which step
            notes.append(f"step {s}: {str(e)[:80]}")
            break
    page.wait_for_timeout(450)
    page.screenshot(path=f"{out}/{shot['name']}{'-' + lang if lang != 'ru' else ''}.png", full_page=full)
    side = page.evaluate("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    if side > 0:
        notes.append(f"sideways {side}")
    if phone and (small := page.evaluate(SMALL)):
        notes.append(f"small {small}")
    if raw := page.evaluate(RAW):
        notes.append(f"raw {raw}")
    if low := low_contrast(page):
        notes.append(f"low contrast {low}")
    ctx.close()
    return notes


def main():
    args = sys.argv[1:]
    langs = None
    if "--all-langs" in args:
        args.remove("--all-langs")
        langs = ["ru", "en", "uk"]
    if len(args) < 2:
        sys.exit(__doc__)
    url, out, want = args[0].rstrip("/"), args[1], args[2:]
    os.makedirs(out, exist_ok=True)
    shots = []
    for f in sorted(glob.glob(f"{HERE}/shots/*.json")):
        group = os.path.basename(f)[:-5]
        for s in json.load(open(f, encoding="utf-8")):
            if not want or any(x == group + ":" or x == s["name"] or x.endswith("*") and s["name"].startswith(x[:-1]) for x in want):
                shots.append(s)
    if not shots:
        sys.exit("no such shot")
    bad = 0
    with sync_playwright() as p:
        browser = p.chromium.launch(channel="chrome", headless=True)
        # One sign-in for all of them: the test accounts of the demo.
        state = {}
        for name, word in (("anna", "correct horse"), ("boris", "battery staple")):
            if name != "anna" and not any(s.get("user") == name for s in shots):
                continue
            ctx = browser.new_context()
            page = ctx.new_page()
            page.goto(url + "/")
            page.get_by_test_id("login-user").fill(name)
            page.get_by_test_id("login-password").fill(word)
            page.get_by_test_id("login-submit").click()
            page.get_by_test_id("user-menu").wait_for(timeout=10000)
            state[name] = ctx.storage_state()
            ctx.close()
        for s in shots:
            for lang in langs or [s.get("lang", "ru")]:
                notes = shoot(browser, url, out, s, lang, state)
                bad += bool(notes)
                print(s["name"] + ("" if lang == "ru" else f" ({lang})"), "ok" if not notes else notes, flush=True)
        browser.close()
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
