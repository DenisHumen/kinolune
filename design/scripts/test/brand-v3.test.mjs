// SPDX-License-Identifier: MPL-2.0
// Unit tests for the logo v3 sources (DSN-058): `npm test` in design/.

import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { test } from 'node:test';
import { Resvg } from '@resvg/resvg-js';
import { V3, stale } from '../brand-build-v3.mjs';
import { files } from '../../brand/v3/src/mark.mjs';
import { CANDIDATES, FLAT_SIZES, SIZES } from '../../brand/v3/src/poses.mjs';

const svg = files();
const render = (s, size) => new Resvg(s.replaceAll('currentColor', '#000'), { fitTo: { mode: 'width', value: size } }).render();
/** Opacity at a point of the 1024 grid. */
const at = (img, x, y) => img.pixels[(Math.floor((y * img.height) / 1024) * img.width + Math.floor((x * img.width) / 1024)) * 4 + 3];

test('SVG files and rendered pictures belong to the present sources', async () => {
  assert.deepEqual(await stale(), []);
});

test('the flat mark is one colour: moon and button, both filled, apart from each other', () => {
  for (const name of ['mark.svg', 'mark-small.svg']) {
    assert.deepEqual([...new Set(svg[name].match(/fill="[^"]+"/g))], ['fill="currentColor"'], name);
    const img = render(svg[name], 512);
    assert.equal(at(img, 150, 600), 255, `${name}: body of the moon`);
    assert.equal(at(img, 720, 465), 255, `${name}: middle of the button`);
    assert.equal(at(img, 530, 450), 0, `${name}: gap between them`);
    assert.equal(at(img, 900, 150), 0, `${name}: outside`);
  }
});

test('the mark stays inside its canvas', () => {
  for (const name of ['mark.svg', 'mark-small.svg']) {
    const img = render(svg[name], 256);
    for (let i = 0; i < 1024; i += 4) for (const [x, y] of [[i, 0], [i, 1023], [0, i], [1023, i]]) assert.equal(at(img, x, y), 0, name);
  }
});

test('at 16 and 24 px the straight side of the button stands on a pixel', () => {
  for (const [size, x] of [[16, 9], [24, 14]]) {
    const img = render(svg[`icon-${size}.svg`], size);
    const y = Math.floor(size * 0.46);
    const lum = (X) => img.pixels[(y * size + X) * 4];
    assert.ok(lum(x) > 245 && lum(x - 1) < 60, `${size} px: ${lum(x - 1)} | ${lum(x)}`);
  }
});

test('every size has its own picture', async () => {
  for (const s of [...Object.keys(SIZES).map(Number), ...FLAT_SIZES]) {
    const b = await readFile(path.join(V3, 'icon', `icon-${s}.png`));
    // A checkout without Git LFS has a pointer here.
    if (b.subarray(0, 7).toString() !== 'version') assert.equal(b.readUInt32BE(16), s);
  }
  assert.ok(Object.keys(CANDIDATES).length >= 6);
});
