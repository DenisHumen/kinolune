#!/usr/bin/env node
// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): the SVG files of design/brand/v3 from src/mark.mjs.
//   node scripts/brand-build-v3.mjs           write them
//   node scripts/brand-build-v3.mjs --check   fail if one is stale, or if the pictures were
//                                             rendered from other sources than the present ones
// The pictures of the glass need a graphics card and Chrome: scripts/brand-render-v3.mjs.

import { createHash } from 'node:crypto';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { files } from '../brand/v3/src/mark.mjs';

export const V3 = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'brand', 'v3');
const SOURCES = ['src/glass.frag', 'src/post.frag', 'src/render.js', 'src/poses.mjs', 'src/mark.mjs'];

/** Fingerprint of everything the pictures are made from (line endings do not count). */
export async function sourceHash() {
  const h = createHash('sha256');
  for (const s of SOURCES) h.update(`${s}\n${(await readFile(path.join(V3, s), 'utf8')).replace(/\r\n/g, '\n')}`);
  return h.digest('hex');
}

export async function stale() {
  const bad = [];
  for (const [name, svg] of Object.entries(files())) {
    const now = await readFile(path.join(V3, name), 'utf8').catch(() => '');
    if (now.replace(/\r\n/g, '\n') !== svg) bad.push(`${name}: run npm run brand:v3`);
  }
  const info = JSON.parse(await readFile(path.join(V3, 'rendered.json'), 'utf8').catch(() => '{}'));
  if (info.sources !== (await sourceHash())) bad.push('rendered.json: the sources changed after the last npm run brand:v3:render');
  return bad;
}

export async function writeSvg() {
  for (const [name, svg] of Object.entries(files())) {
    await mkdir(path.dirname(path.join(V3, name)), { recursive: true });
    await writeFile(path.join(V3, name), svg);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.includes('--check')) {
    const bad = await stale();
    if (bad.length) {
      console.error(`brand v3 is stale:\n  ${bad.join('\n  ')}`);
      process.exit(1);
    }
    console.log('brand v3: up to date');
  } else {
    await writeSvg();
    console.log('brand v3: SVG written');
  }
}
