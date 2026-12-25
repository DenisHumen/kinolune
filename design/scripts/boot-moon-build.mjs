#!/usr/bin/env node
// SPDX-License-Identifier: MPL-2.0
//
// The moving moon of the Kinolune OS start screen (DIST-043): renders one loop with the shader of
// the logo, keeps the few pictures between which a cross-fade looks the same as the motion itself,
// and writes them with the pictures of the bar and the table of times into the Plymouth theme
// distro/branding/plymouth/kinolune. Run by hand after a change of brand/v3/src or brand/v3/boot:
//   PLAYWRIGHT=<path to playwright-core/index.mjs> [CHROME=<path>] npm run boot:moon
//   npm run boot:moon -- --bar        only the bar and the password field, drawn without a browser
// Like the logo it needs Chrome with WebGL 2. boot/rendered.json keeps the fingerprint of the
// sources; scripts/test/boot-moon.test.mjs compares it and the theme.

import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { deflateSync } from 'node:zlib';
import { CANVAS, LOOP, REST, pose } from '../brand/v3/boot/motion.mjs';

const DESIGN = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
export const V3 = path.join(DESIGN, 'brand', 'v3');
export const THEME = path.join(DESIGN, '..', 'distro', 'branding', 'plymouth', 'kinolune');
const SOURCES = ['src/glass.frag', 'src/post.frag', 'src/render.js', 'src/poses.mjs', 'boot/motion.mjs'];
/** The loop is judged at this many moments a second. */
const DENSE = 25;
/** How far (of 255) the 40 worst pixels of a cross-fade may be from the real picture. */
const LIMIT = 20;
const LONGEST = 12; // moments between two pictures

export async function sourceHash() {
  const h = createHash('sha256');
  for (const f of SOURCES) h.update((await readFile(path.join(V3, f), 'utf8')).replaceAll('\r\n', '\n'));
  return h.digest('hex');
}

// ---- PNG -------------------------------------------------------------------------------------

const CRC = Array.from({ length: 256 }, (_, n) => {
  for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1;
  return n >>> 0;
});
function chunk(type, data) {
  const b = Buffer.alloc(data.length + 12);
  b.writeUInt32BE(data.length, 0);
  b.write(type, 4, 'latin1');
  data.copy(b, 8);
  let c = 0xffffffff;
  for (let i = 4; i < data.length + 8; i++) c = CRC[(c ^ b[i]) & 255] ^ (c >>> 8);
  b.writeUInt32BE((c ^ 0xffffffff) >>> 0, data.length + 8);
  return b;
}
/** PNG of `ch` bytes per pixel (3: RGB, 4: RGBA) or of palette numbers. */
export function encodePng(w, h, px, ch, palette = null) {
  const head = Buffer.alloc(13);
  head.writeUInt32BE(w, 0);
  head.writeUInt32BE(h, 4);
  head.set([8, palette ? 3 : ch === 4 ? 6 : 2, 0, 0, 0], 8);
  const bpp = palette ? 1 : ch, line = w * bpp, rows = [];
  for (let y = 0; y < h; y++) {
    const at = (x, dy) => (x < 0 || y - dy < 0 ? 0 : px[(y - dy) * line + x]);
    let best = null, least = Infinity;
    for (const f of palette ? [0, 1, 2, 4] : [0, 1, 2, 3, 4]) {
      const r = Buffer.alloc(line + 1);
      r[0] = f;
      let sum = 0;
      for (let x = 0; x < line; x++) {
        const a = at(x - bpp, 0), b = at(x, 1), c = x < bpp ? 0 : at(x - bpp, 1);
        let p = 0;
        if (f === 1) p = a;
        else if (f === 2) p = b;
        else if (f === 3) p = (a + b) >> 1;
        else if (f === 4) {
          const [pa, pb, pc] = [Math.abs(b - c), Math.abs(a - c), Math.abs(a + b - 2 * c)];
          p = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
        }
        const v = (at(x, 0) - p) & 255;
        r[x + 1] = v;
        sum += v < 128 ? v : 256 - v;
      }
      if (sum < least) [best, least] = [r, sum];
      if (palette) break; // numbers of colours have no slopes
    }
    rows.push(best);
  }
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head),
    ...(palette ? [chunk('PLTE', Buffer.from(palette))] : []),
    chunk('IDAT', deflateSync(Buffer.concat(rows), { level: 9, memLevel: 9 })), chunk('IEND', Buffer.alloc(0)),
  ]);
}

/** 256 colours for one picture: k-means in the space of square roots, where the eye is even. */
function toPalette(px, w) {
  // Steps nobody sees, and a fixed fine grain between them: without it the quiet slopes of the
  // dark glass turn into stripes on a large screen.
  const N = 100, GRAIN = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];
  const eye = Float32Array.from({ length: 256 }, (_, v) => Math.sqrt(v / 255) * N);
  const id = (i) => {
    const p = i / 3, g = (GRAIN[(Math.floor(p / w) % 4) * 4 + (p % w) % 4] + 0.5) / 16;
    const q = (v) => (v < 3 ? 0 : Math.min(N, Math.floor(eye[v] + g)));
    return (q(px[i]) << 14) | (q(px[i + 1]) << 7) | q(px[i + 2]);
  };
  const count = new Map();
  for (let i = 0; i < px.length; i += 3) count.set(id(i), (count.get(id(i)) ?? 0) + 1);
  const keys = [...count.keys()].filter((k) => k).sort((a, b) => a - b);
  const pts = keys.map((k) => [(k >> 14) / N, ((k >> 7) & 127) / N, (k & 127) / N, Math.sqrt(count.get(k))]);
  const byLight = pts.map((_, i) => i).sort((a, b) => pts[a][1] - pts[b][1]);
  const c = Array.from({ length: 255 }, (_, i) => pts[byLight[Math.floor(((i + 0.5) / 255) * pts.length)]].slice(0, 3));
  const near = new Uint8Array(pts.length);
  for (let round = 0; round < 14; round++) {
    const sum = c.map(() => [0, 0, 0, 0]);
    let far = 0, farAt = 0;
    pts.forEach((p, i) => {
      let least = Infinity;
      for (let j = 0; j < 255; j++) {
        const d = (p[0] - c[j][0]) ** 2 + (p[1] - c[j][1]) ** 2 + (p[2] - c[j][2]) ** 2;
        if (d < least) [least, near[i]] = [d, j];
      }
      if (least * p[3] > far) [far, farAt] = [least * p[3], i];
      const s = sum[near[i]];
      for (let k = 0; k < 3; k++) s[k] += p[k] * p[3];
      s[3] += p[3];
    });
    if (round < 13) sum.forEach((s, j) => { c[j] = s[3] ? s.slice(0, 3).map((v) => v / s[3]) : pts[farAt].slice(0, 3); });
  }
  const at = new Map(keys.map((k, i) => [k, near[i] + 1]));
  const out = new Uint8Array(px.length / 3);
  for (let i = 0; i < out.length; i++) out[i] = at.get(id(3 * i)) ?? 0;
  return [out, [0, 0, 0, ...c.flat().map((v) => Math.round(v * v * 255))]];
}

// ---- The bar: a line of light in a glass groove ----------------------------------------------

export const BAR = { w: 240, h: 6, room: 16 };
export const FIELD = { w: 320, h: 48 };
const round = (x, y, x0, x1, r) => Math.hypot(Math.max(x0 + r - x, 0, x - (x1 - r)), y) - r;
const mixv = (a, b, t) => a.map((v, i) => v + (b[i] - v) * t);
const drawBar = (k, w, f) => sample(k, w, 2 * BAR.room, (x, y) => f(x, y - BAR.room)); // y from its middle
/** Draws f(x, y) => [r, g, b, a] (0..1) with 4x4 samples a pixel. */
function sample(k, w, h, f) {
  const W = w * k, H = h * k, px = Buffer.alloc(W * H * 4), S = 4;
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
    const s = [0, 0, 0, 0];
    for (let i = 0; i < S * S; i++) {
      const c = f((x + ((i % S) + 0.5) / S) / k, (y + (Math.floor(i / S) + 0.5) / S) / k);
      for (let j = 0; j < 3; j++) s[j] += c[j] * c[3];
      s[3] += c[3];
    }
    if (s[3] / (S * S) < 1 / 510) continue;
    for (let j = 0; j < 3; j++) px[(y * W + x) * 4 + j] = Math.round((s[j] / s[3]) * 255);
    px[(y * W + x) * 4 + 3] = Math.round((s[3] / (S * S)) * 255);
  }
  return encodePng(W, H, px, 4);
}
/** Over: colour and opacity of `b` above `a`. */
const over = (a, b) => {
  const al = b[3] + a[3] * (1 - b[3]);
  return al ? [...[0, 1, 2].map((i) => (b[i] * b[3] + a[i] * a[3] * (1 - b[3])) / al), al] : [0, 0, 0, 0];
};
/** The place for a password: the same glass, larger. And one dot of what is typed. */
const drawField = (k) => sample(k, FIELD.w, FIELD.h, (x, y) => {
  const d = round(x, y - FIELD.h / 2, 0.5, FIELD.w - 0.5, FIELD.h / 2 - 0.5), v = y / FIELD.h;
  const inside = [...mixv([0.045, 0.047, 0.053], [0.085, 0.09, 0.1], v), step(0.6, -0.6, d)];
  return over(inside, [0.78, 0.84, 0.95, step(0.6, -0.6, d) * step(-1.4, -0.4, d) * (0.16 + 0.3 * v * v + 0.22 * (1 - v) ** 3)]);
});
const drawDot = (k) => sample(k, 10, 10, (x, y) => [0.957, 0.957, 0.961, step(0.5, -0.5, Math.hypot(x - 5, y - 5) - 4)]);
const step = (e0, e1, x) => { const t = Math.min(1, Math.max(0, (x - e0) / (e1 - e0))); return t * t * (3 - 2 * t); };
function groove(x, y) { // cut into the dark: a shade above, a thin line of light below
  const d = round(x, y, BAR.room, BAR.room + BAR.w, BAR.h / 2);
  const v = y / (BAR.h / 2);
  const inside = [...mixv([0.035, 0.037, 0.042], [0.1, 0.105, 0.118], (v + 1) / 2), step(0.05, -0.05, d)];
  const lip = [0.72, 0.8, 0.95, step(0.05, -0.05, d) * step(-1.1, -0.35, d) * (0.1 + 0.42 * Math.max(0, v) ** 2)];
  return over(inside, lip);
}
// The light has a beginning or an end, the other side is endless: a light of any length is the
// left part of one picture and the right part of the other.
function light(x, y, from, to) {
  const r = 1.6, d = round(x, y, from, to, r);
  const core = [0.965, 0.975, 1, step(0.45, -0.45, d)];
  const out = Math.max(d, 0), front = step(-9, 3, x - to);
  const halo = 0.15 * Math.exp(-((out / 2.4) ** 2)) + 0.05 * Math.exp(-((out / 6) ** 2));
  const tint = mixv([0.8, 0.88, 1], [1, 0.9, 0.78], front * step(2.4, -1, Math.abs(y) - 1)); // warm at the very end
  return over([...tint, halo * step(BAR.room, BAR.room - 5, Math.abs(y))], core);
}
export const barPictures = (k) => ({
  'groove.png': drawBar(k, BAR.w + 2 * BAR.room, groove),
  'light.png': drawBar(k, BAR.w + 2 * BAR.room, (x, y) => light(x, y, BAR.room + 1, 1e4)),
  'end.png': drawBar(k, BAR.w + 2 * BAR.room, (x, y) => light(x, y, -1e4, BAR.room + BAR.w - 1)),
  'field.png': drawField(k),
  'dot.png': drawDot(k),
});

// ---- The moon --------------------------------------------------------------------------------

/** The moments (of 25 a second) whose pictures are kept. `f(i)`: RGB of the moment i. */
export function chooseKeys(n, f) {
  const off = (a, b) => {
    let worst = 0;
    const [p, q] = [f(a), f(b % n)];
    for (let i = a + 1; i < b; i++) {
      const r = f(i), t = (i - a) / (b - a), hist = new Uint32Array(256);
      for (let x = 0; x < r.length; x += 3) {
        let d = 0;
        for (let k = 0; k < 3; k++) d = Math.max(d, Math.abs(r[x + k] - p[x + k] * (1 - t) - q[x + k] * t));
        hist[Math.floor(d)]++;
      }
      let left = 40, sum = 0;
      for (let v = 255; left > 0; v--) { const m = Math.min(left, hist[v]); sum += m * v; left -= m; }
      worst = Math.max(worst, sum / 40);
    }
    return worst;
  };
  const keys = [0];
  while (keys.at(-1) < n) {
    let b = keys.at(-1) + 1;
    while (b < n && b - keys.at(-1) < LONGEST && off(keys.at(-1), b + 1) < LIMIT) b++;
    keys.push(b);
  }
  return keys.slice(0, -1);
}

export const two = (i) => String(i).padStart(2, '0');
/** The lines the theme needs to know about the pictures. */
export const table = (keys) => [`LOOP = ${LOOP};`, `KEYS = ${keys.length};`, `rest = ${keys.reduce((a, k, i) => (Math.abs(k / DENSE - REST) < Math.abs(keys[a] / DENSE - REST) ? i : a), 0)};`,
  ...Array.from({ length: Math.ceil(keys.length / 8) }, (_, r) => keys.slice(r * 8, r * 8 + 8).map((k, i) => `at[${r * 8 + i}] = ${k / DENSE};`).join(' '))].join('\n');

const writeBars = async (k) => { for (const [n, b] of Object.entries(barPictures(k))) await writeFile(path.join(THEME, `${k}x`, n), b); };

async function main() {
  if (process.argv.includes('--bar')) return Promise.all([1, 2].map(writeBars)); // no browser
  const { chromium } = await import(process.env.PLAYWRIGHT ? pathToFileURL(process.env.PLAYWRIGHT).href : 'playwright-core');
  const server = createServer(async (q, r) => {
    const name = path.basename(q.url);
    r.setHeader('content-type', name.endsWith('.js') ? 'text/javascript' : name ? 'text/plain' : 'text/html');
    r.end(name ? await readFile(path.join(V3, 'src', name)).catch(() => '') : '<!doctype html><title>.</title><body>');
  }).listen(0, '127.0.0.1');
  await new Promise((ok) => server.once('listening', ok));
  const browser = await chromium.launch({
    headless: true, args: ['--ignore-gpu-blocklist', '--mute-audio'],
    ...(process.env.CHROME ? { executablePath: process.env.CHROME } : { channel: 'chrome' }),
  });
  try {
    const tab = await browser.newPage();
    await tab.goto(`http://127.0.0.1:${server.address().port}/`);
    await tab.evaluate(async () => { window.render = await (await import('/render.js')).createRenderer(); });
    // On black, without the noise of the renderer in the dark: it would only cost bytes.
    const shot = async (t, size, passes) => {
      const s = await tab.evaluate(async ([o, n, p]) => {
        const a = await window.render(o, n, p), out = new Uint8Array(n * n * 3);
        for (let i = 0; i < n * n; i++) {
          const v = [0, 1, 2].map((k) => Math.round((a[4 * i + k] * a[4 * i + 3]) / 255));
          if (Math.max(...v) > 1) out.set(v, 3 * i);
        }
        let str = '';
        for (let i = 0; i < out.length; i += 32768) str += String.fromCharCode(...out.subarray(i, i + 32768));
        return btoa(str);
      }, [pose(t), size, passes]);
      return Buffer.from(s, 'base64');
    };
    const n = LOOP * DENSE, dense = [];
    for (let i = 0; i < n; i++) dense.push(await shot(i / DENSE, CANVAS, 32));
    const keys = chooseKeys(n, (i) => dense[i]);
    for (const k of [1, 2]) {
      const dir = path.join(THEME, `${k}x`);
      await rm(dir, { recursive: true, force: true });
      await mkdir(dir, { recursive: true });
      let bytes = 0;
      const put = async (name, b) => { bytes += b.length; await writeFile(path.join(dir, name), b); };
      for (const [i, m] of keys.entries()) {
        const size = CANVAS * k, px = k === 1 ? dense[m] : await shot(m / DENSE, size, 32);
        const [idx, pal] = k === 1 ? [px, null] : toPalette(px, size);
        await put(`moon-${two(i)}.png`, encodePng(size, size, idx, 3, pal));
      }
      await writeBars(k);
      console.log(`${k}x: ${keys.length} pictures, ${Math.round(bytes / 1024)} KiB`);
    }
    const script = path.join(THEME, 'kinolune.script');
    const text = (await readFile(script, 'utf8')).replaceAll('\r\n', '\n');
    await writeFile(script, text.replace(/(# <keys>[^\n]*\n)[\s\S]*?(# <\/keys>)/, (_, a, b) => `${a}${table(keys)}\n${b}`));
    await writeFile(path.join(V3, 'boot', 'rendered.json'), `${JSON.stringify({ sources: await sourceHash(), keys }, null, 0)}\n`);
  } finally {
    await browser.close();
    server.close();
  }
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
