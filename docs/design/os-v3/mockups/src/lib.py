import os, re
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICONS = 'svg'
EXTRA = {
 'power': '<path d="M12 2v10"/><path d="M18.4 6.6a9 9 0 1 1-12.8 0"/>',
 'sleep': '<path d="M4 5h8l-8 10h8"/><path d="M15 13h5l-5 6h5"/>',
 'bluetooth': '<path d="m7 7 10 10-5 5V2l5 5L7 17"/>',
 'sliders': '<path d="M4 6h8M16 6h4M4 12h2M10 12h10M4 18h8M16 18h4"/><circle cx="14" cy="6" r="2"/><circle cx="8" cy="12" r="2"/><circle cx="14" cy="18" r="2"/>',
 'tasks': '<path d="M10 6h10M10 12h10M10 18h10M4 6l1 1 2-2M4 12l1 1 2-2M4 18l1 1 2-2"/>',
 'pool': '<path d="M12 3 3 7.5l9 4.5 9-4.5L12 3Z"/><path d="m3 12 9 4.5 9-4.5"/><path d="m3 16.5 9 4.5 9-4.5"/>',
 'panel': '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M9 4v16"/>',
 'remote': '<rect x="8" y="2" width="8" height="20" rx="3"/><circle cx="12" cy="7" r="1.5"/><path d="M12 12h.01M12 16h.01"/>',
 'access': '<circle cx="12" cy="4.5" r="1.5"/><path d="M5 8l7 1.5L19 8M12 9.5V14m0 0-3 7m3-7 3 7"/>',
 'copy': '<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15V5a2 2 0 0 1 2-2h10"/>',
 'backspace': '<path d="M21 5H9l-6 7 6 7h12a1 1 0 0 0 1-1V6a1 1 0 0 0-1-1Z"/><path d="m12 9 6 6m0-6-6 6"/>',
 'shift': '<path d="M12 4 4 13h4v6h8v-6h4Z"/>',
 'terminal': '<path d="m5 8 4 4-4 4M12 16h7"/>',
 'appearance': '<circle cx="12" cy="12" r="9"/><path d="M12 3a9 9 0 0 1 0 18Z" fill="currentColor"/>',
 'users': '<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20a6.5 6.5 0 0 1 13 0M16 4.6a3.5 3.5 0 0 1 0 6.8M18 14.5a6.5 6.5 0 0 1 3.5 5.5"/>',
 'min': '<path d="M6 12h12"/>', 'max': '<rect x="6" y="6" width="12" height="12" rx="1.5"/>',
 'pad': '<path d="M7 7h10a5 5 0 0 1 5 5v2a3 3 0 0 1-5.4 1.8L16 15H8l-.6.8A3 3 0 0 1 2 14v-2a5 5 0 0 1 5-5Z"/><path d="M7 10v3M5.5 11.5h3M16 10.5h.01M18 12.5h.01"/>',
 'eject': '<path d="M12 5 5 14h14Z"/><path d="M5 19h14"/>',
 'spark': '',
}
STROKE = {12:1.25,16:1.5,20:1.5,22:1.5,24:1.75,28:2,32:2.25,36:2.5,40:2.5,48:3.25,64:4,96:6,160:10}
def ic(name, size=16, style=''):
    if name in EXTRA: inner = EXTRA[name]
    else:
        s = open(f'{ICONS}/{name}.svg').read()
        inner = re.search(r'<svg[^>]*>(.*)</svg>', s, re.S).group(1)
    sw = STROKE.get(size, size/16) * 24 / size
    return f'<svg class="i" width="{size}" height="{size}" viewBox="0 0 24 24" stroke-width="{sw:.3f}" style="{style}">{inner}</svg>'

MOON = 'M553.13 169.55A318 318 0 1 0 845.79 593.61A258 258 0 1 1 553.13 169.55Z'
PLAY = 'M780.03 416.83A40 40 0 0 1 780.03 486.11L648.03 562.32A40 40 0 0 1 588.03 527.68L588.03 375.26A40 40 0 0 1 648.03 340.62Z'
def mark(size, color='#F4F4F5', style=''):
    return f'<svg width="{size}" height="{size}" viewBox="150 150 724 724" style="display:block;{style}"><path fill="{color}" d="{MOON}"/><path fill="{color}" d="{PLAY}"/></svg>'

PAL = [
 ('#1B2633','#2B3A4C','#22303F','#172230','#D9DCE2'),
 ('#33231C','#6B3A2C','#4A2A22','#2A1A16','#E2B48A'),
 ('#12292C','#24545B','#1A3E44','#0E1F22','#BFE0DC'),
 ('#1F1F26','#3A3A46','#2C2C36','#17171C','#C9CAD6'),
 ('#2A2036','#51407A','#3A2D57','#1D1626','#D7C8EE'),
 ('#1E2A1E','#3E5A3C','#2D422C','#162016','#D9E2B8'),
 ('#33291A','#6E5630','#4D3C22','#241C12','#EAD9A8'),
 ('#2B1C22','#6A3144','#472331','#1E1318','#F0C2CC'),
]
def art(k, w=410, h=231, moon=True, mpos=None):
    a,b,c,d,m = PAL[k % len(PAL)]
    v = k % 4
    mx, my, mr = [(0.72,0.36,0.19),(0.3,0.52,0.2),(0.5,0.78,0.3),(0.78,0.24,0.08)][v]
    if mpos: mx, my, mr = mpos
    hills = [
      f'<path fill="{b}" d="M0 {h*.62} L{w*.2} {h*.5} L{w*.42} {h*.6} L{w*.66} {h*.46} L{w} {h*.58} V{h} H0Z"/><path fill="{c}" d="M0 {h*.76} L{w*.3} {h*.66} L{w*.6} {h*.78} L{w} {h*.68} V{h} H0Z"/><path fill="{d}" d="M0 {h*.9} L{w*.5} {h*.82} L{w} {h*.9} V{h} H0Z"/>',
      f'<rect fill="{b}" y="{h*.56}" width="{w}" height="{h*.16}"/><rect fill="{c}" y="{h*.72}" width="{w}" height="{h*.14}"/><rect fill="{d}" y="{h*.86}" width="{w}" height="{h*.14}"/>',
      f'<circle fill="{b}" cx="{w*.5}" cy="{h}" r="{h*.95}"/><circle fill="{c}" cx="{w*.5}" cy="{h}" r="{h*.72}"/><circle fill="{d}" cx="{w*.5}" cy="{h}" r="{h*.5}"/>',
      f'<rect fill="{b}" x="0" y="{h*.52}" width="{w*.16}" height="{h}"/><rect fill="{c}" x="{w*.13}" y="{h*.3}" width="{w*.14}" height="{h}"/><rect fill="{b}" x="{w*.3}" y="{h*.66}" width="{w*.2}" height="{h}"/><rect fill="{c}" x="{w*.5}" y="{h*.4}" width="{w*.17}" height="{h}"/><rect fill="{b}" x="{w*.7}" y="{h*.5}" width="{w*.2}" height="{h}"/><rect fill="{d}" x="{w*.86}" y="{h*.62}" width="{w*.14}" height="{h}"/>',
    ][v]
    order = (hills, f'<circle fill="{m}" cx="{w*mx}" cy="{h*my}" r="{h*mr}"/>')
    body = (order[1]+order[0]) if v != 2 else (order[0]+order[1])
    if not moon: body = hills
    return f'<svg viewBox="0 0 {w} {h}" preserveAspectRatio="xMidYMid slice" width="{w}" height="{h}" style="display:block"><rect fill="{a}" width="{w}" height="{h}"/>{body}</svg>'

def page(name, w, h, body, cls='', title=''):
    html = f'''<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>{title or name}</title>
<link rel="stylesheet" href="assets/base.css"><style>html,body{{width:{w}px;height:{h}px;overflow:hidden}}</style></head>
<body><div class="frame {cls}" style="width:{w}px;height:{h}px">{body}</div></body></html>'''
    open(f'{ROOT}/{name}.html', 'w').write(html)
    return (name, w, h)

def lamp(kind, extra=''):
    return f'<i class="lamp {kind} {extra}"></i>'
