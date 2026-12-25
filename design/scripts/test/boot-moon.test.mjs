// SPDX-License-Identifier: MPL-2.0
// Unit tests of the moving moon of the Kinolune OS start screen (DIST-043): `npm test` in design/.

import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { test } from 'node:test';
import { inflateSync } from 'node:zlib';
import { BAR, FIELD, THEME, V3, barPictures, chooseKeys, encodePng, sourceHash, table, two } from '../boot-moon-build.mjs';
import { CANVAS, LOOP, curve, pose } from '../../brand/v3/boot/motion.mjs';

const pngSize = (b) => [b.readUInt32BE(16), b.readUInt32BE(20)];
const script = (await readFile(path.join(THEME, 'kinolune.script'), 'utf8')).replaceAll('\r\n', '\n');
const rendered = JSON.parse(await readFile(path.join(V3, 'boot', 'rendered.json'), 'utf8'));

test('the pictures belong to the present shader and motion', async () => {
  assert.equal(rendered.sources, await sourceHash(), 'run npm run boot:moon');
  assert.ok(script.includes(table(rendered.keys)), 'the table of times in kinolune.script');
});

test('the loop has no seam: the light is away and the glass moves on evenly', () => {
  const [a, b] = [pose(0), pose(LOOP)];
  assert.ok(a.beam[1] < 1e-9 && b.beam[1] < 1e-9);
  const step = (k, t) => pose(t + 0.01)[k] - pose(t)[k];
  for (const k of ['yaw', 'pitch']) {
    assert.ok(Math.abs(a[k] - b[k]) < 1e-9, k);
    assert.ok(Math.abs(step(k, 0) - step(k, LOOP - 0.01)) < 1e-4, `speed of ${k}`);
    assert.ok(Math.max(...Array.from({ length: 80 }, (_, i) => Math.abs(pose(i / 10)[k]))) < 0.21, `${k} stays within 12 degrees`);
  }
});

test('a curve goes through its points and never turns back between them', () => {
  const c = curve([[0, 0], [1, 1], [3, 1.5], [4, 4]]);
  assert.deepEqual([c(0), c(1), c(3), c(4)], [0, 1, 1.5, 4]);
  for (let i = 0; i < 80; i++) assert.ok(c((i + 1) / 20) >= c(i / 20) - 1e-9, `at ${i / 20}`);
});

test('a slow stretch needs few pictures, a quick one many', () => {
  const light = (i) => (i < 20 ? i * 0.1 : 2 + (i - 20) ** 2 * 0.6);
  const f = (i) => Uint8Array.from({ length: 300 }, () => Math.min(255, light(i)));
  const keys = chooseKeys(40, f);
  assert.equal(keys[0], 0);
  assert.ok(keys.filter((k) => k < 20).length <= 3, keys.join());
});

test('theme: every picture at both scales, sizes, a small initramfs', async () => {
  for (const k of [1, 2]) {
    const dir = path.join(THEME, `${k}x`), names = await readdir(dir);
    const want = [...rendered.keys.map((_, i) => `moon-${two(i)}.png`), 'dot.png', 'end.png', 'field.png', 'groove.png', 'light.png'];
    assert.deepEqual(names.sort(), want.sort());
    let bytes = 0;
    for (const n of names) {
      const b = await readFile(path.join(dir, n));
      bytes += b.length;
      const size = n.startsWith('moon') ? [CANVAS, CANVAS] : { 'dot.png': [10, 10], 'field.png': [FIELD.w, FIELD.h] }[n] ?? [BAR.w + 2 * BAR.room, 2 * BAR.room];
      assert.deepEqual(pngSize(b), size.map((v) => v * k), n);
    }
    assert.ok(bytes < 2.5 * 1024 * 1024, `${k}x: ${bytes}`);
  }
});

test('the bar: pictures are the ones the script draws', async () => {
  // Pixels, not bytes: another zlib packs differently.
  const raw = (b) => { const at = b.indexOf('IDAT'); return inflateSync(b.subarray(at + 4, at + 4 + b.readUInt32BE(at - 4))); };
  for (const [n, b] of Object.entries(barPictures(1))) assert.ok(raw(b).equals(raw(await readFile(path.join(THEME, '1x', n)))), `${n}: npm run boot:moon -- --bar`);
});

test('PNG: filters undo to the same pixels', () => {
  const px = Uint8Array.from({ length: 4 * 3 * 3 }, (_, i) => (i * 37) & 255);
  const b = encodePng(4, 3, px, 3), at = b.indexOf('IDAT');
  const r = inflateSync(b.subarray(at + 4, at + 4 + b.readUInt32BE(at - 4))), out = Buffer.alloc(px.length);
  for (let y = 0; y < 3; y++) for (let x = 0; x < 12; x++) {
    const get = (dx, dy) => (x < dx || y < dy ? 0 : out[(y - dy) * 12 + x - dx]);
    const [a, u, c] = [get(3, 0), get(0, 1), get(3, 1)], f = r[y * 13];
    const p = a + u - c, [pa, pb, pc] = [a, u, c].map((v) => Math.abs(p - v));
    out[y * 12 + x] = r[y * 13 + 1 + x] + [0, a, u, (a + u) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? u : c][f];
  }
  assert.deepEqual([...out], [...px]);
});
