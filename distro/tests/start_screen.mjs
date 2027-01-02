// SPDX-License-Identifier: MPL-2.0
// BUG-967: the question about the disk key on the start screen. The Plymouth theme
// (branding/plymouth/kinolune/kinolune.script) is run here as JavaScript: its language is nearly
// the same, and only what the screen says is looked at.   node distro/tests/start_screen.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const script = readFileSync(new URL('../branding/plymouth/kinolune/kinolune.script', import.meta.url), 'utf8');

function start() {
  const on = {};
  const sprite = () => ({ image: null, shown: 1, SetImage(i) { this.image = i; }, GetImage() { return this.image; }, SetOpacity(o) { this.shown = o; },
    SetPosition() {}, SetX() {}, SetY() {}, SetZ() {} });
  const image = (words) => ({ words, GetWidth: () => 10, GetHeight: () => 10, Crop: () => image() });
  const Image = () => image();
  Image.Text = (words) => image(words);
  const g = { NULL: null, Image, Sprite: sprite, Math: { Int: Math.trunc, Min: Math.min, Clamp: (v, a, b) => Math.min(Math.max(v, a), b) },
    String: (s) => ({ Length: () => s.length, SubString: (a, b) => s.slice(a, b) }),
    Window: new Proxy({}, { get: () => () => 800 }),
    Plymouth: new Proxy({ GetMode: () => 'boot' }, { get: (t, k) => t[k] ?? ((f) => { on[k] = f; }) }) };
  g.global = g;
  let js = script.replace(/"[^"\n]*"|#.*/g, (x) => (x[0] === '#' ? '' : x)).replace(/\bfun (\w+)/g, 'global.$1 = function');
  // a.b.c = … and a[i] = … make the folders a and a.b by themselves there.
  for (const [, path] of js.matchAll(/\b([a-z_]+(?:\.[a-z_]+)*)(?:\.[a-z_]+|\[[^\]]+\])\s*=[^=]/g)) {
    path.split('.').filter((x) => x !== 'global').reduce((at, x) => (at[x] ??= {}), g);
  }
  // A plain name assigned in a function lives in it.
  js = js.replace(/function (\([^)]*\)) (\{[\s\S]*?\n\})/g, (all, args, body) => {
    const own = new Set([...body.matchAll(/(?<![.\w])([a-z]\w*)\s*(?:=(?!=)|\+\+)/g)].map((m) => m[1]));
    return `function ${args} ${own.size ? body.replace('{', `{ var ${[...own].filter((x) => !args.includes(x)).concat('_').join(', ')};`) : body}`;
  });
  // Every name is one of the theme, also one that is not there yet.
  new Function('g', `with (g) { ${js} }`)(new Proxy(g, { has: (_, k) => typeof k === 'string' }));
  return { on, says: () => (g.note.sprite.shown ? g.note.sprite.image?.words ?? '' : '') };
}

const Q = 'Please enter passphrase or recovery key for disk root (kinolune-root):';
const RIGHT = { en: ['recovery key, with the dashes', 'does not open the disk'], uk: ['запасний ключ, із дефісами', 'не відкриває диск'], ru: ['запасной ключ, с дефисами', 'не открывает диск'] };
for (const [lang, [ask, wrong]] of Object.entries(RIGHT)) {
  const s = start();
  s.on.SetDisplayPasswordFunction(Q, 0); // the question may come before the language
  s.on.SetUpdateStatusFunction(`kinolune-lang=${lang}`);
  assert.ok(s.says().includes(ask) && !s.says().includes(wrong), `${lang}: ${s.says()}`);
  for (let i = 1; i <= 71; i++) s.on.SetDisplayPasswordFunction(Q, i);
  s.on.SetDisplayNormalFunction();
  assert.equal(s.says(), '', `${lang}: nothing is said about a right key`);
  s.on.SetDisplayPasswordFunction(Q, 0); // asked again: the key was wrong
  assert.ok(s.says().includes(wrong) && s.says().includes(ask), `${lang}: no answer to a wrong key: ${s.says()}`);
  s.on.SetDisplayPasswordFunction(Q, 1);
  s.on.SetDisplayHotplugFunction(); // another screen takes over
  assert.ok(s.says().includes(wrong), `${lang}: the answer is lost`);
}
const s = start();
s.on.SetUpdateStatusFunction('kinolune-lang=ru');
s.on.SetUpdateStatusFunction('systemd-journald.service'); // what systemd says all the time
s.on.SetUpdateStatusFunction('kinolune-lang=xx');
s.on.SetDisplayPasswordFunction('Passphrase for disk backup:', 0);
assert.equal(s.says(), 'Passphrase for disk backup:', 'the question about another disk stays as it is');
console.log('start screen: question and answer about the disk key OK');
