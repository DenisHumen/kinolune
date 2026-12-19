import json, os, subprocess, sys
root = 'docs/design/os-v3/mockups'
CH = 'chrome-headless-shell'
lst = []
for f in ('tv.json', 'os.json'):
    p = f'{root}/src/{f}'
    if os.path.exists(p): lst += json.load(open(p))
only = sys.argv[1:]
if only: lst = [x for x in lst if any(x[0].startswith(o) for o in only)]
for name, w, h in lst:
    subprocess.run([CH, '--headless', '--no-sandbox', '--hide-scrollbars', '--force-device-scale-factor=1', f'--window-size={w},{h}',
                    '--virtual-time-budget=1500', f'--screenshot={root}/png/{name}.png', f'file://{root}/{name}.html'], stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
print(len(lst), 'shots')
