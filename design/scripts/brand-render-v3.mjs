#!/usr/bin/env node
// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): renders the glass into design/brand/v3 with Chrome (WebGL 2).
// Run by hand after a change in brand/v3/src. Chrome and playwright-core (Apache-2.0) are not
// dependencies of this package:
//   PLAYWRIGHT=<path to playwright-core/index.mjs> [CHROME=<path to chrome>] npm run brand:v3:render
//   ... npm run brand:v3:render -- --sheets DIR [--photo FILE]   also the sheets for viewing;
//                                             FILE: a picture to put beside the logo
// The pictures depend a little on the graphics card, so they are not compared byte for byte;
// rendered.json keeps the fingerprint of the sources, and brand:v3:check compares that.

import { createServer } from 'node:http';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { V3, sourceHash, writeSvg } from './brand-build-v3.mjs';
import { BASE, CANDIDATES, SIZES, ON_LIGHT, FLAT_SIZES } from '../brand/v3/src/poses.mjs';

const arg = (name) => (process.argv.includes(name) ? process.argv[process.argv.indexOf(name) + 1] : null);
const { chromium } = await import(process.env.PLAYWRIGHT ? pathToFileURL(process.env.PLAYWRIGHT).href : 'playwright-core');
const BRAND = path.join(V3, '..');
const TYPES = { '.js': 'text/javascript', '.mjs': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png', '.webp': 'image/webp' };

await writeSvg();
const server = createServer(async (q, r) => {
  const name = decodeURIComponent(q.url.slice(1));
  const file = name === 'photo' ? arg('--photo') : path.join(name.startsWith('brand/') ? BRAND : path.join(V3, 'src'), name.replace(/^brand\//, ''));
  r.setHeader('content-type', name ? (TYPES[path.extname(file ?? '')] ?? 'text/plain') : 'text/html');
  try {
    r.end(name ? await readFile(file) : '<!doctype html><title>.</title><body>');
  } catch {
    r.writeHead(404).end();
  }
}).listen(0, '127.0.0.1');
await new Promise((ok) => server.once('listening', ok));
const browser = await chromium.launch({
  headless: true,
  args: ['--ignore-gpu-blocklist', '--mute-audio'],
  ...(process.env.CHROME ? { executablePath: process.env.CHROME } : { channel: 'chrome' }),
});

try {
  const tab = await browser.newPage();
  tab.on('pageerror', (e) => console.error(String(e)));
  await tab.goto(`http://127.0.0.1:${server.address().port}/`);
  await tab.evaluate(async () => {
    const { createRenderer } = await import('/render.js');
    const render = await createRenderer();
    const canvas = (w, h = w) => Object.assign(document.createElement('canvas'), { width: w, height: h });
    const img = async (url) => {
      const i = new Image();
      i.src = url;
      await i.decode();
      return i;
    };
    const glass = async (o, size, passes) => {
      const c = canvas(size);
      c.getContext('2d').putImageData(new ImageData(await render(o, size, passes), size, size), 0, 0);
      return c;
    };
    const encode = async (c, type) => {
      const b = await new Promise((ok) => c.toBlob(ok, type, 0.97));
      const a = new Uint8Array(await b.arrayBuffer());
      let s = '';
      for (let i = 0; i < a.length; i += 32768) s += String.fromCharCode(...a.subarray(i, i + 32768));
      return btoa(s);
    };
    window.kit = { canvas, img, glass, encode };
  });
  const save = async (name, data) => {
    const file = path.join(V3, name);
    await mkdir(path.dirname(file), { recursive: true });
    await writeFile(file, Buffer.from(data, 'base64'));
    console.log(`${name} ${Math.round((data.length * 0.75) / 1024)} KiB`);
  };
  const shot = (o, size, { passes = 48, under = null, type = 'image/png' } = {}) => tab.evaluate(async ([p, s, n, u, t]) => {
    const g = await kit.glass(p, s, n);
    const c = kit.canvas(s), x = c.getContext('2d');
    if (u?.startsWith('#')) {
      x.fillStyle = u;
      x.fillRect(0, 0, s, s);
    } else if (u) x.drawImage(await kit.img(u), 0, 0, s, s);
    x.drawImage(g, 0, 0);
    return kit.encode(c, t);
  }, [{ ...BASE, ...o }, size, passes, under, type]);
  const flat = (url, size) => tab.evaluate(async ([u, s]) => {
    const c = kit.canvas(s);
    c.getContext('2d').drawImage(await kit.img(u), 0, 0, s, s);
    return kit.encode(c, 'image/png');
  }, [url, size]);

  const wide = { fit: 1.22 }; // the master fills its canvas; a tile leaves more air
  await save('master/glass-2048.png', await shot(wide, 2048, { passes: 64 }));
  await save('master/glass-black-2048.webp', await shot(wide, 2048, { passes: 64, under: '#050506', type: 'image/webp' }));
  for (const [size, o] of Object.entries(SIZES)) {
    await save(`glass/glass-${size}.png`, await shot({ ...o, fit: (o.fit ?? BASE.fit) * 0.86 }, +size));
    if (size >= 48 && size <= 256) await save(`glass/glass-on-light-${size}.png`, await shot({ ...o, ...ON_LIGHT, fit: (o.fit ?? BASE.fit) * 0.86 }, +size));
    await save(`icon/icon-${size}.png`, await shot(o, +size, { under: '/brand/v3/layers/tile.svg' }));
  }
  for (const size of FLAT_SIZES) await save(`icon/icon-${size}.png`, await flat(`/brand/v3/icon-${size}.svg`, size));
  await save('layers/glass-1024.png', await shot({ rim: 0.12, rimW: 0.014 }, 1024));
  await save('layers/glass-tinted-1024.png', await shot({ rim: 0.3, rimW: 0.02, grey: true }, 1024));
  for (const k of ['C', 'D']) await save(`runners-up/${k}-768.webp`, await shot(CANDIDATES[k][1], 768, { under: '#050506', type: 'image/webp' }));
  await writeFile(path.join(V3, 'rendered.json'), `${JSON.stringify({ sources: await sourceHash() }, null, 2)}\n`);

  const dir = arg('--sheets');
  if (dir) {
    const { sheets } = await import('../brand/v3/src/sheets.mjs');
    await mkdir(dir, { recursive: true });
    for (const [name, data] of Object.entries(await sheets(tab, { photo: Boolean(arg('--photo')) }))) await writeFile(path.join(dir, name), Buffer.from(data, 'base64'));
    console.log(`sheets: ${path.resolve(dir)}`);
  }
} finally {
  await browser.close();
  server.close();
}
