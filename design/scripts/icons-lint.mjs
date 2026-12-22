// SPDX-License-Identifier: MPL-2.0
// Icon linter (DSN-004): checks every icons/svg/*.svg against the style rules
// in icons/svg/README.md. Exit code 1 on any violation. No dependencies.

import { pathToFileURL } from 'node:url';
import { readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { DESIGN_DIR, NAME_RE, REPO_DIR, SPDX_TAG, loadManifest, loadSources } from './lib/icons.mjs';

const ALLOWED_ELEMENTS = new Set(['path', 'circle', 'ellipse', 'rect', 'line', 'polyline', 'polygon', 'g']);
const ALLOWED_PAINT = new Set(['none', 'currentColor']);
const MAX_BYTES = 4096;

/** Returns a list of problems for one SVG source; empty list = OK. */
export function lintSvg(name, src, { strokeWidths = [1.75, 2] } = {}) {
  const errors = [];
  const err = (m) => errors.push(`${name}: ${m}`);

  if (!NAME_RE.test(name)) err('file name must be kebab-case');
  if (Buffer.byteLength(src) > MAX_BYTES) err(`larger than ${MAX_BYTES} bytes, optimise it (npm run icons:import)`);
  if (!src.startsWith(`<!-- ${SPDX_TAG}:`)) err('missing SPDX licence comment on the first line');

  const root = src.match(/<svg\b([^>]*)>/);
  if (!root) return [...errors, `${name}: no <svg> root`];
  const attrs = Object.fromEntries([...root[1].matchAll(/([\w:-]+)="([^"]*)"/g)].map((m) => [m[1], m[2]]));
  const expect = (k, v) => attrs[k] !== v && err(`<svg ${k}="${attrs[k] ?? ''}">, expected "${v}"`);
  expect('viewBox', '0 0 24 24');
  expect('fill', 'none');
  expect('stroke', 'currentColor');
  expect('stroke-linecap', 'round');
  expect('stroke-linejoin', 'round');
  if (!strokeWidths.includes(Number(attrs['stroke-width']))) {
    err(`stroke-width="${attrs['stroke-width']}", expected one of ${strokeWidths.join(', ')}`);
  }
  for (const k of ['width', 'height', 'style', 'class']) if (k in attrs) err(`<svg> must not set ${k}`);

  const body = src.slice(root.index + root[0].length);
  for (const m of body.matchAll(/<([a-zA-Z][\w:-]*)\b([^>]*)>/g)) {
    const [, tag, rest] = m;
    if (!ALLOWED_ELEMENTS.has(tag)) {
      err(`element <${tag}> is not allowed (only ${[...ALLOWED_ELEMENTS].join(', ')})`);
      continue;
    }
    for (const a of rest.matchAll(/([\w:-]+)="([^"]*)"/g)) {
      const [, k, v] = a;
      if ((k === 'fill' || k === 'stroke') && !ALLOWED_PAINT.has(v)) err(`<${tag} ${k}="${v}">: colours must be currentColor`);
      if (k === 'stroke-width' && !strokeWidths.includes(Number(v))) err(`<${tag}> overrides stroke-width="${v}"`);
      if (k === 'style' || k === 'class' || k.startsWith('on') || k.endsWith('href')) err(`<${tag}> must not use ${k}`);
    }
  }
  return errors;
}

const KINDS = new Set(['protocol', 'brand', 'own']);
const MARKS = new Set(['neutral', 'official']);

/**
 * Checks icons/sources.json (DSN-007) against the icon manifest and the
 * licence registry. Third-party products need a brand guidelines link that is
 * also recorded in design/LICENSES.md; an official logo additionally needs its
 * files allowed in tools/legal/policy.toml (`brand_allowed`).
 */
export function lintSources(sources, iconNames, { licenses = '', policy = '' } = {}) {
  const errors = [];
  for (const [id, s] of Object.entries(sources.services ?? {})) {
    const err = (m) => errors.push(`sources.json ${id}: ${m}`);
    if (!NAME_RE.test(id)) err('service id must be kebab-case');
    if (!iconNames.has(s.icon)) err(`icon "${s.icon}" is not in icons/manifest.json`);
    if (!KINDS.has(s.kind)) err(`kind "${s.kind}", expected one of ${[...KINDS].join(', ')}`);
    if (!MARKS.has(s.mark)) err(`mark "${s.mark}", expected one of ${[...MARKS].join(', ')}`);
    if (s.kind === 'protocol' && s.mark !== 'neutral') err('a protocol has no owner: mark must be "neutral"');
    if (s.kind !== 'brand') {
      if (s.guidelines) err('guidelines are only for kind "brand"');
      continue;
    }
    if (!/^https:\/\/[^\s]+$/.test(s.guidelines ?? '')) {
      err('a third-party brand needs a "guidelines" https link');
    } else if (!licenses.includes(s.guidelines)) {
      err(`guidelines link ${s.guidelines} is missing in design/LICENSES.md (brand table)`);
    }
    if (s.mark === 'official') {
      if (!Array.isArray(s.files) || s.files.length === 0) err('an official logo lists its repo files in "files"');
      for (const f of s.files ?? []) {
        if (!licenses.includes(f)) err(`${f} is not listed in design/LICENSES.md`);
        if (!policy.includes(`"${f}"`)) err(`${f} is not in brand_allowed (tools/legal/policy.toml)`);
      }
    }
  }
  return errors;
}

async function main() {
  const manifest = await loadManifest();
  const dir = path.join(DESIGN_DIR, 'icons', 'svg');
  const files = (await readdir(dir)).filter((f) => f.endsWith('.svg'));
  const names = new Set(files.map((f) => f.slice(0, -4)));
  const errors = [];

  for (const file of files) {
    const name = file.slice(0, -4);
    if (!(name in manifest.icons)) errors.push(`${name}: not listed in icons/manifest.json`);
    errors.push(...lintSvg(name, await readFile(path.join(dir, file), 'utf8')));
  }
  for (const name of Object.keys(manifest.icons)) {
    if (!names.has(name)) errors.push(`${name}: listed in manifest but icons/svg/${name}.svg is missing`);
    if (!NAME_RE.test(name)) errors.push(`${name}: manifest key must be kebab-case`);
  }

  const sources = await loadSources();
  const licenses = await readFile(path.join(DESIGN_DIR, 'LICENSES.md'), 'utf8');
  const policy = await readFile(path.join(REPO_DIR, 'tools', 'legal', 'policy.toml'), 'utf8').catch(() => '');
  errors.push(...lintSources(sources, new Set(Object.keys(manifest.icons)), { licenses, policy }));

  if (errors.length) {
    console.error(errors.join('\n'));
    console.error(`\nicons:lint failed: ${errors.length} problem(s)`);
    process.exit(1);
  }
  console.log(`icons:lint OK: ${files.length} icons, ${Object.keys(sources.services).length} sources`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main();
