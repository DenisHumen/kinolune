# SPDX-License-Identifier: MPL-2.0
"""PNG of the os-map mockups: python3 shoot.py <out dir> [name ...]. Checks each page too:
errors of the console, sideways scroll, text under 4.5:1, targets under 44 px on a phone.
A screen adds shots without touching this file: screens/<id>.shots.json, [[name, address, width, height, [clicks]]].
Inter: --font <inter.ttf> (the OS serves /static/fonts/inter.ttf itself)."""
import functools, glob, http.server, io, json, os, sys, threading
from playwright.sync_api import sync_playwright

HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.abspath(f'{HERE}/../../..')
args = sys.argv[1:]
FONT = os.environ.get('INTER', '')
if '--font' in args: i = args.index('--font'); FONT = args[i + 1]; del args[i:i + 2]
if not FONT: print('no Inter given (--font inter.ttf): the shots use the fallback font')
OUT = args[0] if args else '/tmp/os-map'; WANT = args[1:]; os.makedirs(OUT, exist_ok=True)

class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
    def translate_path(self, p): return FONT if p.startswith('/static/fonts/') and FONT else super().translate_path(p)

D, T, P = (1440, 900), (1180, 820), (390, 844)
SHOTS = [
    ('home', '#home', *D, []), ('home-full', '#home', *D, ['full']), ('home-fine', '?set=fine#home', *D, []), ('home-new', '?set=new#home', *D, []), ('home-many', '?set=many#home', *D, []), ('home-two', '?set=two#home', *D, []), ('home-nobays', '?set=nobays#home', *D, []), ('home-swap', '?set=swap#home', *D, []), ('home-error', '?state=error#home', *D, []), ('home-loading', '?state=loading#home', *D, []), ('home-offline', '?state=offline#home', *D, []),
    ('create', '#home', *D, ['.new']), ('bell', '#home', *D, ['.bell']), ('me', '#home', *D, ['.me']), ('dock', '#home', *D, ['.job']), ('find', '#home', *D, ['key:Control+k']), ('find-typed', '#home', *D, ['key:Control+k', 'type:заменить']), ('context', '#home', *D, ['right:.tree [data-key="container/immich"]']), ('picked', '#home', *D, ['check:[data-pick="all|disk/wx417k2a"]', 'check:[data-pick="all|disk/wx419f5c"]']), ('dense', '#pool/media/disks', *D, ['.me', '[data-do="rows:dense"]']),
    ('pool', '#pool/media', *D, []), ('pool-full', '#pool/media', *D, ['full']), ('pool-disks', '#pool/media/disks', *D, ['full']), ('pool-folders', '#pool/media/folders', *D, []), ('pool-versions', '#pool/media/versions', *D, []), ('pool-log', '#pool/media/log', *D, []), ('pool-details', '#pool/media/details', *D, []), ('pool-archive', '#pool/archive', *D, []), ('pool-swap', '?set=swap#pool/media', *D, []), ('pool-many', '?set=many#pool/media', *D, []), ('pool-new', '?set=new#pool/media', *D, []), ('pool-nobays', '?set=nobays#pool/media/disks', *D, []), ('pool-error', '?state=error#pool/media', *D, []),
    ('win-swap', '#pool/media', *D, ['.head .main']), ('win-nodisk', '?set=nodisk#pool/media', *D, ['.head .main']), ('win-add', '#pool/media', *D, ['.side [data-do^="dialog:pool/add"]']), ('win-guard', '#pool/media', *D, ['.side [data-do^="dialog:pool/guard"]']), ('win-delete', '#pool/media', *D, ['.side .danger']), ('win-connect', '#home', *D, ['.case [data-do="dialog:home/connect"]']), ('win-films', '#home', *D, ['.todo .row']),
    ('tablet', '#home', *T, []), ('tablet-pool', '#pool/media', *T, []), ('mid', '#home', 820, 1180, ['full']), ('mid-pool', '#pool/media', 820, 1180, []), ('big', '#home', 1920, 1080, []), ('zoom', '#home', 720, 450, []),
    ('phone', '#home', *P, ['full']), ('phone-fine', '?set=fine#home', *P, []), ('phone-new', '?set=new#home', *P, ['full']), ('phone-many', '?set=many#home', *P, ['full']), ('phone-two', '?set=two#home', *P, []), ('phone-all', '#all', *P, ['full']), ('phone-tasks', '#tasks', *P, []), ('phone-pool', '#pool/media', *P, ['full']), ('phone-disks', '#pool/media/disks', *P, []), ('phone-acts', '#pool/media', *P, ['.less']), ('phone-create', '#home', *P, ['.plus']), ('phone-bell', '#home', *P, ['.bell']), ('phone-find', '#home', *P, ['.find']), ('phone-swap', '#pool/media', *P, ['.head .main']),
]
for f in sorted(glob.glob(f'{HERE}/screens/*.shots.json')): SHOTS += [tuple(x) for x in json.load(open(f))]

TEXT = '''()=>{const o=[],w=document.createTreeWalker(document.body,4),top=document.querySelector('dialog[open]')||document.querySelector('.menu');while(w.nextNode()){const n=w.currentNode,e=n.parentElement;if(!n.data.trim()||e.closest('.vh,[hidden],.skip,svg,script')||(top&&!top.contains(e)))continue;const r=document.createRange();r.selectNodeContents(n);const b=r.getBoundingClientRect();if(b.width<2||b.top<0||b.bottom>innerHeight||b.left<0||b.right>innerWidth)continue;const at=document.elementFromPoint(b.x+b.width/2,b.y+b.height/2);if(!at||!(at.contains(e)||e.contains(at)))continue;const c=document.createElement('canvas').getContext('2d');c.fillStyle=getComputedStyle(e).color;c.fillRect(0,0,1,1);o.push([n.data.trim().slice(0,30),[...c.getImageData(0,0,1,1).data],b.x,b.y,b.width,b.height])}return o}'''
SMALL = '''()=>[...document.querySelectorAll('a,button,input')].filter(e=>e.offsetParent&&!e.closest('.skip')&&getComputedStyle(e).pointerEvents!=='none').map(e=>{const r=(e.closest('label')||e).getBoundingClientRect(),a=getComputedStyle(e,'::after'),x=a.position==='absolute'&&a.content!=='none'?8:0;return[(e.ariaLabel||e.textContent).trim().slice(0,26),Math.round(r.width+x),Math.round(r.height+x),x]}).filter(x=>!x[3]&&(x[2]<44||x[1]<44)).map(x=>x.slice(0,3))'''

def lum(c):
    r, g, b = [(v / 12.92 if v <= .03928 else ((v + .055) / 1.055) ** 2.4) for v in (x / 255 for x in c[:3])]
    return .2126 * r + .7152 * g + .0722 * b

def contrast(page):
    from PIL import Image
    texts = page.evaluate(TEXT)
    page.evaluate("()=>{const s=new CSSStyleSheet();s.replaceSync('*{color:transparent!important;text-decoration-color:transparent!important}');document.adoptedStyleSheets=[s]}"); page.wait_for_timeout(250)
    im = Image.open(io.BytesIO(page.screenshot())).convert('RGB'); k = im.width / page.viewport_size['width']; low = []
    for n, c, x, y, w, h in texts:
        px = list(im.crop((int(x * k), int(y * k), int((x + w) * k) + 1, int((y + h) * k) + 1)).resize((16, 4)).get_flattened_data())
        bg = (max if lum(c) > .2 else min)(px, key=lum); a, d = sorted((lum(c), lum(bg)), reverse=True); r = (a + .05) / (d + .05)
        if r < 4.5: low.append((n, round(r, 2)))
    return low

srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Quiet, directory=ROOT)); threading.Thread(target=srv.serve_forever, daemon=True).start()
URL = f'http://127.0.0.1:{srv.server_port}/docs/design/os-map/mockup.html'
with sync_playwright() as p:
    b = p.chromium.launch(channel='chrome', headless=True)
    for name, addr, w, h, steps in SHOTS:
        if WANT and not any(name == x or (x.endswith('*') and name.startswith(x[:-1])) for x in WANT): continue
        notes = []; c = b.new_context(viewport={'width': w, 'height': h}, device_scale_factor=2 if w < 600 else 1); g = c.new_page(); g.set_default_timeout(4000)
        g.on('console', lambda m: notes.append(m.text[:160]) if m.type == 'error' and 'Failed to load resource' not in m.text else None); g.on('pageerror', lambda e: notes.append(f'ERROR {e}'))
        g.goto(URL + addr); g.wait_for_timeout(600); full = False
        for s in steps:
            if s == 'full': full = True; continue
            kind, _, what = s.partition(':') if s.split(':')[0] in ('key', 'type', 'right', 'check', 'wait') else ('click', '', s)
            try:
              loc = lambda: g.locator(what).locator('visible=true').first
              if kind == 'key': g.keyboard.press(what)
              elif kind == 'type': g.keyboard.type(what)
              elif kind == 'wait': g.wait_for_timeout(int(what))
              elif kind == 'right': loc().click(button='right')
              elif kind == 'check': loc().check(force=True)
              else: loc().click()
              g.wait_for_timeout(150)
            except Exception as e: notes.append(f'step {s}: {str(e)[:60]}'); break
        g.wait_for_timeout(450); g.screenshot(path=f'{OUT}/{name}.png', full_page=full)
        side = g.evaluate('document.documentElement.scrollWidth-innerWidth')
        if side > 0: notes.append(f'sideways {side}')
        if w < 600 and (s := g.evaluate(SMALL)): notes.append(f'small {s}')
        if low := contrast(g): notes.append(f'low contrast {low}')
        print(name, 'ok' if not notes else notes, flush=True); c.close()
    b.close()
