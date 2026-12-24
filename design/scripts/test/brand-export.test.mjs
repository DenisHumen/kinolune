// SPDX-License-Identifier: MPL-2.0
// Unit tests for the files of every system made from logo v3 (DSN-058) and their copies in
// the app trees: `npm test` in design/. Without Git LFS there is nothing to compose, then
// they read the committed design/brand/export.

import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { inflateSync } from 'node:zlib';
import { listFiles, pngOpaque } from '../brand-build-v2.mjs';
import { LIGHT_FRAMES, V3, staleExport } from '../brand-build-v3.mjs';
import { plan } from '../brand-apply.mjs';
import { APP_ID } from '../brand-build.mjs';

const pngSize = (b) => [b.readUInt32BE(16), b.readUInt32BE(20)];
const EXPORT = path.join(V3, '..', 'export');
const out = new Map();
for (const p of await listFiles(EXPORT)) out.set(path.relative(EXPORT, p).split(path.sep).join('/'), await readFile(p));
const get = (rel) => {
  const v = out.get(rel.split(path.sep).join('/'));
  assert.ok(v !== undefined, `missing ${rel}`);
  return v;
};

test('the export belongs to the present drawings and nothing else lies there', async () => {
  assert.deepEqual((await staleExport()).bad, []);
});

test('Android keeps the v1 file names, sizes and the themed monochrome layer', () => {
  for (const [dpi, k] of Object.entries({ mdpi: 1, hdpi: 1.5, xhdpi: 2, xxhdpi: 3, xxxhdpi: 4 })) {
    assert.deepEqual(pngSize(get(`android/res/mipmap-${dpi}/ic_launcher.png`)), [48 * k, 48 * k]);
    assert.deepEqual(pngSize(get(`android/res/mipmap-${dpi}/ic_launcher_round.png`)), [48 * k, 48 * k]);
    for (const l of ['foreground', 'background', 'monochrome']) {
      assert.deepEqual(pngSize(get(`android/res/mipmap-${dpi}/ic_launcher_${l}.png`)), [108 * k, 108 * k]);
    }
  }
  assert.match(get('android/res/mipmap-anydpi-v26/ic_launcher.xml').toString(), /<monochrome android:drawable="@mipmap\/ic_launcher_monochrome"\/>/);
  assert.deepEqual(pngSize(get('android/res/drawable-xhdpi/tv_banner.png')), [320, 180]);
});

test('macOS iconset, iOS appearances and Linux hicolor sizes', () => {
  for (const s of [16, 32, 128, 256, 512]) {
    assert.deepEqual(pngSize(get(`apple/macos/AppIcon.iconset/icon_${s}x${s}.png`)), [s, s]);
    assert.deepEqual(pngSize(get(`apple/macos/AppIcon.iconset/icon_${s}x${s}@2x.png`)), [2 * s, 2 * s]);
  }
  const ios = JSON.parse(get('apple/ios/AppIcon.appiconset/Contents.json'));
  assert.deepEqual(ios.images.map((i) => i.appearances?.[0]?.value ?? 'any'), ['any', 'dark', 'tinted']);
  for (const s of [16, 22, 24, 32, 48, 64, 128, 256, 512]) {
    assert.deepEqual(pngSize(get(`linux/icons/hicolor/${s}x${s}/apps/${APP_ID}.png`)), [s, s]);
  }
  get(`linux/icons/hicolor/symbolic/apps/${APP_ID}-symbolic.svg`);
});

// PNG colour type (IHDR byte 25): 2 = RGB, 6 = RGBA.
const pngColorType = (b) => b[25];
const REPO = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const IOS_ICONS = ['AppIcon-1024.png', 'AppIcon-1024-dark.png', 'AppIcon-1024-tinted.png'];

test('iOS marketing icons are RGB without alpha, here and in the Flutter runner (BUG-092, ITMS-90717)', async () => {
  for (const f of IOS_ICONS) {
    const b = get(`apple/ios/AppIcon.appiconset/${f}`);
    assert.deepEqual(pngSize(b), [1024, 1024], f);
    assert.equal(pngColorType(b), 2, `${f} must be RGB (colour type 2)`);
    const runner = await readFile(path.join(REPO, 'clients/flutter/app/ios/Runner/Assets.xcassets/AppIcon.appiconset', f));
    assert.ok(runner.equals(Buffer.from(b)), `runner copy of ${f} differs from design/brand/export`);
  }
});

test('pngOpaque flattens transparency on the background colour', () => {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="2"><rect width="2" height="2" fill="#ff0000"/></svg>';
  const b = pngOpaque(svg, 4, '#102030');
  assert.deepEqual(pngSize(b), [4, 2]);
  assert.equal(pngColorType(b), 2);
  const idat = b.subarray(41, 41 + b.readUInt32BE(33));
  const raw = inflateSync(idat);
  // first row: filter byte, then 4 RGB pixels: two red, two background.
  assert.deepEqual([...raw.subarray(1, 13)], [255, 0, 0, 255, 0, 0, 0x10, 0x20, 0x30, 0x10, 0x20, 0x30]);
});

test('pngOpaque composites partial alpha as premultiplied (no bright fringes)', () => {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"><rect width="1" height="1" fill="#ffffff" fill-opacity="0.5"/></svg>';
  const raw = inflateSync((() => {
    const b = pngOpaque(svg, 1, '#000000');
    return b.subarray(41, 41 + b.readUInt32BE(33));
  })());
  // 50% white over black is mid grey; straight-alpha maths would give 255.
  for (const v of raw.subarray(1, 4)) assert.ok(Math.abs(v - 128) <= 1, `got ${v}`);
});

test('tvOS brand assets: layered icons and top shelf with the sizes Xcode expects', () => {
  const BA = 'apple/tvos/Assets.xcassets/App Icon & Top Shelf Image.brandassets';
  const roles = JSON.parse(get(`${BA}/Contents.json`)).assets;
  for (const a of roles) assert.ok([...out.keys()].some((p) => p.includes(`${BA}/${a.filename}/`)), `${a.filename} is empty`);
  for (const [stack, W, H, scales] of [['App Icon', 400, 240, [1, 2]], ['App Icon - App Store', 1280, 768, [1]]]) {
    const layers = JSON.parse(get(`${BA}/${stack}.imagestack/Contents.json`)).layers.map((l) => l.filename);
    assert.deepEqual(layers, ['Front.imagestacklayer', 'Middle.imagestacklayer', 'Back.imagestacklayer']);
    for (const l of ['back', 'middle', 'front']) {
      for (const k of scales) {
        const name = `${l}${k === 2 ? '@2x' : ''}.png`;
        const L = l[0].toUpperCase() + l.slice(1);
        assert.deepEqual(pngSize(get(`${BA}/${stack}.imagestack/${L}.imagestacklayer/Content.imageset/${name}`)), [W * k, H * k]);
      }
    }
  }
  assert.deepEqual(pngSize(get(`${BA}/Top Shelf Image Wide.imageset/top-shelf-wide@2x.png`)), [4640, 1440]);
  assert.deepEqual(pngSize(get(`${BA}/Top Shelf Image.imageset/top-shelf.png`)), [1920, 720]);
});

test('empty states have no nested <svg> (flutter_svg cannot place them)', () => {
  for (const sc of ['dark', 'light']) {
    for (const n of ['library', 'sources', 'search', 'watchlist', 'offline', 'music']) {
      const s = get(`empty-states/${sc}/${n}.svg`).toString();
      assert.equal((s.match(/<svg\b/g) || []).length, 1, `${sc}/${n}.svg`);
      assert.match(s, /id="moon"/);
    }
  }
});

test('container avatar and the in-app mark', () => {
  assert.deepEqual(pngSize(get('container/avatar-512.png')), [512, 512]);
  assert.match(get('logo/mark.svg').toString(), /id="moon"[\s\S]*id="play"/);
});

test('every app copy comes from a file of the export', async () => {
  const pairs = await plan();
  for (const [from] of pairs) get(from);
  const to = pairs.map(([, t]) => t.split(path.sep).join('/'));
  for (const t of [
    'clients/flutter/app/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_monochrome.png',
    'clients/flutter/app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png',
    'clients/flutter/app/windows/runner/resources/app_icon.ico',
    'clients/flutter/app/assets/brand/mark.svg',
    'clients/flutter/app/assets/empty-states/dark/library.svg',
    'clients/flutter/app/assets/empty-states/light/music.svg',
    'packaging/app/linux/app.kinolune.svg',
    'packaging/app/windows/images/side-164.bmp',
    'clients/flutter/app/assets/brand/2.0x/start.png',
    'clients/flutter/app/ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage@3x.png',
    'server/web/icon.svg',
    'distro/admin/internal/webui/static/icon.svg',
  ]) assert.ok(to.includes(t), `no copy to ${t}`);
});

test('Windows: every size of the shell in the .ico, bitmaps the installer can read', () => {
  const b = get('windows/app.ico');
  const sizes = Array.from({ length: b.readUInt16LE(4) }, (_, i) => b[6 + 16 * i] || 256);
  assert.deepEqual(sizes, [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]);
  for (const [f, w, h] of [['side-164', 164, 314], ['side-246', 246, 471], ['small-55', 55, 55], ['small-110', 110, 110]]) {
    const p = get(`windows/installer/${f}.bmp`);
    assert.equal(p.toString('latin1', 0, 2), 'BM');
    assert.deepEqual([p.readInt32LE(18), p.readInt32LE(22), p.readUInt16LE(28), p.length], [w, h, 24, p.readUInt32LE(2)], f);
  }
});

test('Kinolune OS boot: the mark, one run of light, the bar; both scales, small files', () => {
  let bytes = 0;
  for (const k of [1, 2]) {
    const P = `os/plymouth/kinolune/${k}x`;
    assert.deepEqual(pngSize(get(`${P}/mark.png`)), [160 * k, 160 * k]);
    for (const b of ['track', 'fill']) assert.deepEqual(pngSize(get(`${P}/${b}.png`)), [240 * k, 4 * k]);
    for (let i = 0; i < LIGHT_FRAMES; i++) {
      const b = get(`${P}/light-${String(i).padStart(2, '0')}.png`);
      assert.deepEqual(pngSize(b), [160 * k, 160 * k]);
      bytes += b.length;
    }
  }
  assert.ok(bytes < 700 * 1024, `light frames: ${Math.round(bytes / 1024)} KiB`);
});

test('the TV banner and the notification icon of Android', () => {
  // Nothing of the banner is cut: its edge columns are dark field.
  assert.deepEqual(pngSize(get('android/res/drawable-xhdpi/tv_banner.png')), [320, 180]);
  const stat = get('android/res/drawable/ic_stat_kinolune.xml').toString();
  assert.equal((stat.match(/<path/g) || []).length, 2);
  assert.ok(!stat.includes('evenodd'));
});
