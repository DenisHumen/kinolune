// SPDX-License-Identifier: MPL-2.0
// Website checks (SITE-001), run in CI after `npm run build`:
//   - every locale has the same string keys;
//   - no colour literals in the site's own styles (colours = design tokens);
//   - the build has the pages it must have and nothing at the paths that the
//     APT/DNF repositories own in the same Pages artifact (/apt, /rpm,
//     /kinolune.asc — linux-repo.yml, PKG-023) or the signed manifests
//     (/config, /updates, /channels — tools/release/pages_manifests.sh,
//     SITE-004);
//   - every docs/user page is on the site in every locale (SITE-003);
//   - every internal link and #anchor resolves;
//   - no third-party scripts, styles or fonts (the site promises no trackers);
//   - the Kinolune+ checkout (SUB-010) exists only in a SITE_PLUS=1 build, and
//     Paddle.js is mentioned only there, never as a <script src> tag (the
//     page loads it when the user presses "Pay");
//   - a built checkout matches SITE_PLUS_MODE (SUB-035): sandbox pages carry
//     only a test_ token and the test-mode badge, live pages only a live_
//     token and no badge;
//   - every page names kinolune.com as canonical and sends visitors there
//     (SITE-009): canonical and hreflang only on kinolune.com, never together
//     with noindex; a meta refresh on every page except the Kinolune+
//     checkout, which stays here as noindex without a canonical (like 404);
//     no sitemap or robots.txt that would advertise this copy.
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { locales, strings } from '../src/i18n/strings.mjs';
import { plusMode } from '../src/lib/plus-mode.mjs';
import { checkoutModeErrors } from './plus-check.mjs';
import { ORIGINAL } from '../src/lib/original.mjs';

const site = join(dirname(fileURLToPath(import.meta.url)), '..');
const dist = join(site, 'dist');
const base = (process.env.SITE_BASE ?? '/kinolune').replace(/\/?$/, '/');
const errors = [];

function walk(dir, out = []) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) walk(p, out);
    else out.push(p);
  }
  return out;
}

// 1. Same keys in every locale.
const reference = Object.keys(strings[locales[0]]).sort();
for (const l of locales) {
  const keys = Object.keys(strings[l]).sort();
  for (const k of reference) if (!keys.includes(k)) errors.push(`i18n: "${k}" missing in ${l}`);
  for (const k of keys) if (!reference.includes(k)) errors.push(`i18n: "${k}" only in ${l}`);
  for (const k of keys) if (!String(strings[l][k]).trim()) errors.push(`i18n: "${k}" empty in ${l}`);
}

// 2. Colour literals in own styles.
const colour = /#[0-9a-fA-F]{3,8}\b|\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch)\(|(?<![-\w])(?:white|black)(?![-\w])/;
for (const file of walk(join(site, 'src'))) {
  if (file.includes(`${join('src', 'generated')}`)) continue;
  const text = readFileSync(file, 'utf8');
  let css = '';
  if (file.endsWith('.css')) css = text;
  else if (file.endsWith('.astro')) {
    css = [...text.matchAll(/<style[^>]*>([\s\S]*?)<\/style>|style="([^"]*)"/g)]
      .map((m) => m[1] ?? m[2])
      .join('\n');
  }
  css = css.replace(/\/\*[\s\S]*?\*\//g, '');
  css.split('\n').forEach((line, i) => {
    if (colour.test(line)) errors.push(`colour literal in ${relative(site, file)}: ${line.trim()} (use a --pa-* token)`);
  });
}

// 3–5. The built site.
if (!existsSync(dist)) {
  errors.push('dist/ is missing: run `npm run build` first');
} else {
  const required = [
    'index.html',
    '404.html',
    'favicon.svg',
    'api/openapi.json',
    ...locales.flatMap((l) => [
      `${l}/index.html`,
      // API documentation (DOC-004), generated from docs/api.
      `${l}/api/index.html`,
      `${l}/api/server/index.html`,
      `${l}/api/sync-protocol/index.html`,
      // User guide (SITE-003), rendered from docs/user.
      `${l}/docs/index.html`,
      `${l}/docs/search.json`,
      `${l}/docs/install/index.html`,
    ]),
  ];
  for (const f of required) if (!existsSync(join(dist, f))) errors.push(`build: ${f} is missing`);
  // Kinolune+ checkout (SUB-010, ADR-0218): hidden until the launch.
  const plus = process.env.SITE_PLUS === '1';
  for (const l of locales) {
    const page = `${l}/plus/checkout/index.html`;
    if (plus && !existsSync(join(dist, page))) errors.push(`build: ${page} is missing (SITE_PLUS=1)`);
    if (!plus && existsSync(join(dist, l, 'plus'))) errors.push(`build: /${l}/plus/ is hidden until Kinolune+ launches (SITE_PLUS)`);
    if (plus && existsSync(join(dist, page))) {
      for (const e of checkoutModeErrors(readFileSync(join(dist, page), 'utf8'), plusMode())) errors.push(`${page}: ${e}`);
    }
  }
  for (const f of ['apt', 'rpm', 'kinolune.asc']) {
    if (existsSync(join(dist, f))) errors.push(`build: /${f} belongs to the Linux repositories (linux-repo.yml)`);
  }
  for (const f of ['config', 'updates', 'channels']) {
    if (existsSync(join(dist, f))) errors.push(`build: /${f} belongs to the signed manifests (SITE-004)`);
  }

  const pages = walk(dist).filter((f) => f.endsWith('.html'));
  const idsOf = new Map();
  const ids = (file) => {
    if (!idsOf.has(file)) {
      idsOf.set(file, new Set([...readFileSync(file, 'utf8').matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])));
    }
    return idsOf.get(file);
  };
  const resolve = (path) => {
    const p = join(dist, path);
    if (existsSync(p) && statSync(p).isFile()) return p;
    if (existsSync(join(p, 'index.html'))) return join(p, 'index.html');
    return null;
  };

  for (const page of pages) {
    const html = readFileSync(page, 'utf8');
    const name = relative(dist, page);
    for (const m of html.matchAll(/\s(?:href|src)="([^"]+)"/g)) {
      const url = m[1];
      if (/^(https?:)?\/\//.test(url) || url.startsWith('mailto:')) continue;
      const [path, anchor] = url.split('#');
      let target = page;
      if (path) {
        if (!path.startsWith(base)) {
          errors.push(`${name}: link outside the site base ${base}: ${url}`);
          continue;
        }
        target = resolve(path.slice(base.length));
        if (!target) {
          errors.push(`${name}: broken link ${url}`);
          continue;
        }
      }
      // Browsers decode the anchor: a Russian heading is written %D0… in the link.
      if (anchor && target.endsWith('.html') && !ids(target).has(decodeURIComponent(anchor))) {
        errors.push(`${name}: missing anchor ${url}`);
      }
    }
    for (const m of html.matchAll(/<(script|link)\b[^>]*>/g)) {
      const tag = m[0];
      const ext = /\s(?:src|href)="(?:https?:)?\/\//.test(tag);
      if (ext && (m[1] === 'script' || /rel="(?:stylesheet|preload|modulepreload|preconnect|dns-prefetch)"/.test(tag))) {
        errors.push(`${name}: third-party resource ${tag}`);
      }
    }
    // SITE-009: this copy defers to kinolune.com.
    const plain = name.replaceAll('\\', '/');
    const canon = [...html.matchAll(/<link\b[^>]*rel="canonical"[^>]*>/g)].map((m) => /href="([^"]*)"/.exec(m[0])?.[1]);
    const noindex = /<meta\b[^>]*name="robots"[^>]*content="[^"]*noindex/.test(html);
    const checkout = /^[a-z]{2}\/plus\/checkout\/index\.html$/.test(plain);
    if (plain === '404.html' || checkout) {
      // Pages that stay on this copy: noindex, and no canonical with it.
      if (canon.length) errors.push(`${name}: a noindex page must not have a canonical link`);
      if (!noindex) errors.push(`${name}: must be noindex (SITE-009)`);
    } else {
      if (canon.length !== 1 || !canon[0]?.startsWith(`${ORIGINAL}/`)) errors.push(`${name}: canonical must point to ${ORIGINAL}/ (SITE-009)`);
      if (noindex) errors.push(`${name}: noindex together with canonical`);
    }
    for (const m of html.matchAll(/<link\b[^>]*hreflang="[^"]*"[^>]*>/g)) {
      if (!/href="([^"]*)"/.exec(m[0])?.[1]?.startsWith(`${ORIGINAL}/`)) errors.push(`${name}: hreflang must point to ${ORIGINAL}/: ${m[0]}`);
    }
    const refresh = /<meta\b[^>]*http-equiv="refresh"[^>]*content="0; url=([^"]*)"/.exec(html)?.[1];
    if (!checkout && !refresh?.startsWith(`${ORIGINAL}/`)) errors.push(`${name}: no redirect to ${ORIGINAL}/ (SITE-009)`);
    if (checkout && refresh) errors.push(`${name}: the Kinolune+ checkout must not redirect`);
    if (/@import\s+url\(\s*["']?https?:|fonts\.googleapis/.test(html)) errors.push(`${name}: third-party font or style`);
    if (/paddle\.com/.test(html) && !/^[a-z]{2}\/plus\/checkout\/index\.html$/.test(name.replaceAll('\\', '/'))) {
      errors.push(`${name}: Paddle is allowed only on the Kinolune+ checkout page`);
    }
  }
  for (const css of walk(dist).filter((f) => f.endsWith('.css'))) {
    if (/url\(\s*["']?(?:https?:)?\/\//.test(readFileSync(css, 'utf8'))) {
      errors.push(`${relative(dist, css)}: third-party url() in CSS`);
    }
  }
  // SITE-009: nothing that advertises the github.io copy to search engines.
  for (const f of walk(dist).map((f) => relative(dist, f).replaceAll('\\', '/'))) {
    if (/^sitemap.*\.xml$/.test(f)) errors.push(`build: ${f} would advertise this copy; kinolune.com has the sitemap (SITE-009)`);
    if (f === 'robots.txt' && /github\.io/.test(readFileSync(join(dist, f), 'utf8'))) errors.push('build: robots.txt names github.io (SITE-009)');
  }
  // User guide (SITE-003): every docs/user page is on the site in every
  // locale, and the search index covers it.
  const userDir = join(site, '..', 'user');
  const slugs = new Set(
    readdirSync(userDir)
      .filter((d) => /^[a-z]{2}$/.test(d))
      .flatMap((d) => readdirSync(join(userDir, d)))
      .map((f) => /^\d+-([a-z0-9-]+)\.md$/.exec(f)?.[1])
      .filter(Boolean),
  );
  for (const l of locales) {
    for (const slug of slugs) {
      if (!existsSync(join(dist, l, 'docs', slug, 'index.html'))) errors.push(`build: ${l}/docs/${slug}/ is missing`);
    }
    const index = join(dist, l, 'docs', 'search.json');
    if (existsSync(index)) {
      const covered = new Set(JSON.parse(readFileSync(index, 'utf8')).map((r) => r.p));
      for (const slug of slugs) if (!covered.has(slug)) errors.push(`search: ${l}/docs/search.json lacks ${slug}`);
    }
  }
  console.log(`site check: ${pages.length} pages, guide: ${slugs.size} sections`);
}

if (errors.length) {
  for (const e of errors) console.error(`✗ ${e}`);
  process.exit(1);
}
console.log('site check: OK');
