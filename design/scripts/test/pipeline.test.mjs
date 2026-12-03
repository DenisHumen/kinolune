// SPDX-License-Identifier: MPL-2.0
// Unit tests for the design pipeline: `npm test` in design/.

import assert from 'node:assert/strict';
import { test } from 'node:test';
import { deflateRawSync } from 'node:zlib';
import { checkValue, contrast, flatten, hexToRgb, over, resolve, validateSet } from '../lib/dtcg.mjs';
import { SPDX_TAG, camelCase, loadManifest, loadSources } from '../lib/icons.mjs';
import { lintSources, lintSvg } from '../icons-lint.mjs';
import { dartSources, swiftSources } from '../icons-build.mjs';
import { unzipEntry } from '../fonts-fetch.mjs';
import { validate } from '../validate-tokens.mjs';
import { camelName } from '../lib/tokens-model.mjs';

const color = (hex, alpha) => ({ colorSpace: 'srgb', components: hexToRgb(hex), hex, ...(alpha !== undefined && { alpha }) });

test('repository tokens validate', async () => {
  const { errors, pairs } = await validate();
  assert.deepEqual(errors, []);
  assert.ok(pairs > 40);
});

test('WCAG contrast: white on black is 21:1, compositing works', () => {
  assert.equal(contrast([1, 1, 1], [0, 0, 0]).toFixed(1), '21.0');
  assert.deepEqual(over(color('#ffffff', 0.5), [0, 0, 0]), [0.5, 0.5, 0.5]);
});

test('broken and mistyped references are reported', () => {
  const errors = [];
  const m = flatten(
    {
      a: { $type: 'color', $value: color('#000000') },
      b: { $type: 'color', $value: '{missing.token}' },
      c: { $type: 'dimension', $value: '{a}' },
      d: { $type: 'number', $value: '{e}' },
      e: { $type: 'number', $value: '{d}' },
    },
    't',
    errors,
  );
  const out = validateSet(m, 'x').join('\n');
  assert.match(out, /\{missing\.token\} does not resolve/);
  assert.match(out, /\{a\} is color, expected dimension/);
  assert.match(out, /reference cycle/);
});

test('structure errors: token with children, untyped token, bad values', () => {
  const errors = [];
  const m = flatten({ g: { $value: 1, child: { $value: 2 } }, u: { $value: 'x' }, $bogus: 1 }, 't', errors);
  assert.ok(errors.some((e) => /must not contain child/.test(e)));
  assert.ok(errors.some((e) => /unknown reserved key/.test(e)));
  assert.ok(validateSet(m, 'x').some((e) => /no \$type/.test(e)));
  assert.match(checkValue('color', { colorSpace: 'srgb', components: [1, 0, 0], hex: '#00ff00' }), /does not match/);
  assert.match(checkValue('dimension', { value: 4, unit: 'pt' }), /dimension/);
  assert.equal(checkValue('cubicBezier', [0.2, 0.8, 0.2, 1]), null);
});

test('resolve follows nested references inside composites', () => {
  const m = flatten(
    {
      c: { $type: 'color', $value: color('#000000', 0.5) },
      d: { $type: 'dimension', $value: { value: 4, unit: 'px' } },
      s: { $type: 'shadow', $value: { color: '{c}', offsetX: '{d}', offsetY: '{d}', blur: '{d}' } },
    },
    't',
    [],
  );
  assert.equal(resolve(m, 's').color.alpha, 0.5);
  assert.equal(resolve(m, 's').blur.value, 4);
});

test('icon linter accepts the house style and rejects violations', () => {
  const ok = `<!-- ${SPDX_TAG}: ISC -->` + '\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14"/></svg>\n';
  assert.deepEqual(lintSvg('add', ok), []);
  const bad = ok.replace('viewBox="0 0 24 24"', 'viewBox="0 0 32 32"').replace('<path d', '<path fill="#f00" d').replace('</svg>', '<image href="x.png"/></svg>');
  const errs = lintSvg('Bad_Name', bad).join('\n');
  assert.match(errs, /kebab-case/);
  assert.match(errs, /viewBox/);
  assert.match(errs, /currentColor/);
  assert.match(errs, /<image> is not allowed/);
  assert.match(lintSvg('x', ok.replace('1.75', '1')).join(), /stroke-width/);
});

test('names: kebab-case to camelCase, reserved words suffixed', () => {
  assert.equal(camelCase('skip-forward'), 'skipForward');
  assert.equal(camelCase('repeat'), 'repeatIcon');
  assert.equal(camelName('bg.elevated-2'), 'bgElevated2');
  assert.equal(camelName('media-badge.live.bg'), 'mediaBadgeLiveBg');
});

test('unzipEntry reads deflated entries', () => {
  const name = 'a.txt';
  const data = Buffer.from('hello hello hello');
  const comp = deflateRawSync(data);
  const local = Buffer.alloc(30);
  local.writeUInt32LE(0x04034b50, 0);
  local.writeUInt16LE(8, 8);
  local.writeUInt32LE(comp.length, 18);
  local.writeUInt32LE(data.length, 22);
  local.writeUInt16LE(name.length, 26);
  const central = Buffer.alloc(46);
  central.writeUInt32LE(0x02014b50, 0);
  central.writeUInt16LE(8, 10);
  central.writeUInt32LE(comp.length, 20);
  central.writeUInt32LE(data.length, 24);
  central.writeUInt16LE(name.length, 28);
  central.writeUInt32LE(0, 42);
  const cdStart = 30 + name.length + comp.length;
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(1, 8);
  eocd.writeUInt16LE(1, 10);
  eocd.writeUInt32LE(46 + name.length, 12);
  eocd.writeUInt32LE(cdStart, 16);
  const zip = Buffer.concat([local, Buffer.from(name), comp, central, Buffer.from(name), eocd]);
  assert.equal(unzipEntry(zip, name).toString(), data.toString());
  assert.throws(() => unzipEntry(zip, 'nope'), /not found/);
});

test('source registry: brands need guidelines recorded in LICENSES.md, official logos need brand_allowed', () => {
  const icons = new Set(['source-cloud', 'network-share']);
  const url = 'https://example.org/brand';
  const ok = {
    services: {
      smb: { icon: 'network-share', kind: 'protocol', mark: 'neutral' },
      acme: { icon: 'source-cloud', kind: 'brand', mark: 'neutral', guidelines: url },
    },
  };
  assert.deepEqual(lintSources(ok, icons, { licenses: `| Acme | — | ${url} |` }), []);

  const bad = {
    services: {
      Bad_Id: { icon: 'nope', kind: 'thing', mark: 'shiny' },
      proto: { icon: 'network-share', kind: 'protocol', mark: 'official' },
      noLink: { icon: 'source-cloud', kind: 'brand', mark: 'neutral' },
      unrecorded: { icon: 'source-cloud', kind: 'brand', mark: 'neutral', guidelines: url },
      logo: { icon: 'source-cloud', kind: 'brand', mark: 'official', guidelines: url, files: ['design/brand/acme.svg'] },
    },
  };
  const out = lintSources(bad, icons, { licenses: '', policy: '' }).join('\n');
  for (const want of ['kebab-case', 'not in icons/manifest.json', 'kind "thing"', 'mark "shiny"', 'must be "neutral"',
    'needs a "guidelines" https link', 'missing in design/LICENSES.md', 'not in brand_allowed']) {
    assert.match(out, new RegExp(want.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
  }
});

test('repository source registry is complete and passes the linter', async () => {
  const { services } = await loadSources();
  const manifest = await loadManifest();
  const { readFile } = await import('node:fs/promises');
  const licenses = await readFile(new URL('../../LICENSES.md', import.meta.url), 'utf8');
  assert.deepEqual(lintSources({ services }, new Set(Object.keys(manifest.icons)), { licenses }), []);
  // Every source kind of the app and the services named in DSN-007.
  for (const id of ['local', 'smb', 'nfs', 'webdav', 'sftp', 'ftp', 'plex', 'jellyfin', 'emby', 'subsonic', 'dlna',
    'playlist', 'kinolune', 'nextcloud', 'mega', 'google-drive', 'onedrive', 'dropbox', 'twitch', 'tmdb']) {
    assert.ok(services[id], `sources.json: ${id} missing`);
  }
});

test('source code generation: Dart enum and Swift keyword-safe kinds', () => {
  const services = {
    'google-drive': { icon: 'source-cloud', kind: 'brand', mark: 'neutral', guidelines: 'https://x.test/b' },
    smb: { icon: 'network-share', kind: 'protocol', mark: 'neutral' },
  };
  const d = dartSources(services);
  assert.match(d, /googleDrive\('google-drive', PaIcon\.sourceCloud, PaSourceKind\.brand, 'https:\/\/x\.test\/b'\),/);
  assert.match(d, /smb\('smb', PaIcon\.networkShare, PaSourceKind\.protocol, null\);/);
  const s = swiftSources(services);
  assert.match(s, /case `protocol`, brand, own/);
  assert.match(s, /case \.smb: return \.`protocol`/);
  assert.match(s, /case \.googleDrive: return "https:\/\/x\.test\/b"/);
});
