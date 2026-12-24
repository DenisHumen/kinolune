#!/usr/bin/env node
// SPDX-License-Identifier: MPL-2.0
//
// Copy the current brand export (design/brand/export, logo v3 glass moon, DSN-058) into
// every app and package tree that keeps its own copy of the icons:
//   Flutter app: Android mipmaps, TV banner, start and notification pictures, iOS and macOS icons,
//                Windows app_icon.ico, in-app mark, start screen, empty-state illustrations
//   tvOS TVApp:  layered App Icon & Top Shelf asset catalog
//   watchOS app: AppIcon
//   Linux:       hicolor PNG/SVG/symbolic icons and AppStream metainfo for AppImage, deb and rpm (packaging/app/linux)
//   Web pages:   the server's page and the web management of Kinolune OS
//   Installer:   pictures of the Windows installer
// The OS image (distro/rootfs) has its own copy script that needs no Node: distro/branding/sync-assets.sh.
//
//   node scripts/brand-apply.mjs           copy
//   node scripts/brand-apply.mjs --check   fail if a copy differs from design/brand/export (CI)

import { copyFile, mkdir, readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const DESIGN = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const REPO = path.join(DESIGN, '..');
const EXPORT = path.join(DESIGN, 'brand', 'export');
const APP = 'clients/flutter/app';

async function walk(dir) {
  const res = [];
  for (const e of await readdir(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) res.push(...(await walk(p)));
    else res.push(p);
  }
  return res;
}

/** [from (relative to design/brand/export), to (relative to the repo root)] */
export async function plan() {
  const pairs = [];
  const tree = async (from, to) => {
    for (const p of await walk(path.join(EXPORT, from))) {
      const rel = path.relative(path.join(EXPORT, from), p);
      pairs.push([path.join(from, rel), path.join(to, rel)]);
    }
  };
  // Flutter app — Android: same file names as before, the manifest stays unchanged.
  await tree('android/res', `${APP}/android/app/src/main/res`);
  // Flutter app — iOS icon and launch picture.
  await tree('apple/ios', `${APP}/ios/Runner/Assets.xcassets`);
  // Flutter app — macOS asset catalog (Flutter's file names, Contents.json unchanged).
  const mac = `${APP}/macos/Runner/Assets.xcassets/AppIcon.appiconset`;
  for (const [px, src] of [[16, '16x16'], [32, '32x32'], [64, '32x32@2x'], [128, '128x128'], [256, '256x256'], [512, '512x512'], [1024, '512x512@2x']]) {
    pairs.push([`apple/macos/AppIcon.iconset/icon_${src}.png`, `${mac}/app_icon_${px}.png`]);
  }
  // Flutter app — Windows exe icon (also the installer icon, packaging/app/windows/installer.sh).
  pairs.push(['windows/app.ico', `${APP}/windows/runner/resources/app_icon.ico`]);
  // Windows installer (packaging/app/windows/kinolune.iss).
  await tree('windows/installer', 'packaging/app/windows/images');
  // Flutter app — the mark drawn by KinoluneLogo (about, onboarding, side bar) and the start screen.
  pairs.push(['logo/mark.svg', `${APP}/assets/brand/mark.svg`]);
  pairs.push(['logo/mark-on-light.svg', `${APP}/assets/brand/mark-on-light.svg`]);
  await tree('app', `${APP}/assets/brand`);
  // Web pages of the server and of Kinolune OS.
  pairs.push(['web/favicon.svg', 'server/web/icon.svg']);
  pairs.push(['web/favicon.svg', 'distro/admin/internal/webui/static/icon.svg']);
  // Flutter app — empty-state illustrations (DSN-016) drawn by EmptyState (DSN-021).
  await tree('empty-states/dark', `${APP}/assets/empty-states/dark`);
  await tree('empty-states/light', `${APP}/assets/empty-states/light`);
  // tvOS app.
  await tree('apple/tvos/Assets.xcassets', 'clients/apple/TVApp/Resources/Assets.xcassets');
  // Apple Watch app (EXT-002).
  pairs.push(['apple/ios/AppIcon.appiconset/AppIcon-1024.png', 'clients/apple/WatchApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png']);
  // Linux AppImage, deb and rpm.
  await tree('linux/icons', 'packaging/app/linux/icons');
  pairs.push(['linux/icons/hicolor/scalable/apps/app.kinolune.svg', 'packaging/app/linux/app.kinolune.svg']);
  // AppStream metainfo (DSN-016): software centres read it from /usr/share/metainfo.
  pairs.push(['linux/app.kinolune.metainfo.xml', 'packaging/app/linux/app.kinolune.metainfo.xml']);
  return pairs;
}

async function main() {
  const check = process.argv.includes('--check');
  const pairs = await plan();
  const errs = [];
  for (const [from, to] of pairs) {
    const src = path.join(EXPORT, from);
    const dst = path.join(REPO, to);
    if (check) {
      const [a, b] = await Promise.all([readFile(src), readFile(dst).catch(() => null)]);
      if (!b || !a.equals(b)) errs.push(`stale: ${to} (from design/brand/export/${from})`);
    } else {
      await mkdir(path.dirname(dst), { recursive: true });
      await copyFile(src, dst);
    }
  }
  if (errs.length) {
    console.error(`brand:apply:check FAILED (run \`npm run brand:apply\`):\n  ${errs.join('\n  ')}`);
    process.exit(1);
  }
  console.log(`brand:apply${check ? ':check OK' : ''}: ${pairs.length} files`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await main();
