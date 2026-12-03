// SPDX-License-Identifier: MPL-2.0
// Copies the shared design assets into the site before a build (SITE-001):
// generated design tokens (colours come only from here, so the palette v2
// swap in design/tokens needs no site change), the logo, favicons and the
// release screenshots, and the API spec and schemas (DOC-004). The copies
// are git-ignored. The user guide's screenshots too (SITE-003).
import { copyFileSync, mkdirSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const site = join(dirname(fileURLToPath(import.meta.url)), '..');
const repo = join(site, '..', '..');

const files = [
  ['design/tokens/generated/web/tokens.css', 'src/generated/tokens.css'],
  ['design/brand/export/logo/lockup-dark.svg', 'public/assets/lockup-dark.svg'],
  ['design/brand/export/web/favicon.svg', 'public/favicon.svg'],
  ['design/brand/export/web/favicon.ico', 'public/favicon.ico'],
  ['design/brand/export/web/apple-touch-icon.png', 'public/apple-touch-icon.png'],
  ['docs/screenshots/0.1/desktop-home.png', 'public/assets/desktop-home.png'],
  ['docs/screenshots/0.1/phone-home.png', 'public/assets/phone-home.png'],
  ['docs/screenshots/0.1/tv-home.png', 'public/assets/tv-home.png'],
  // API documentation (DOC-004): the generated server spec and the schemas,
  // downloadable next to the pages that render them.
  ['docs/api/openapi.json', 'public/api/openapi.json'],
  ['docs/api/remote-config.schema.json', 'public/api/remote-config.schema.json'],
  ['docs/api/releases.schema.json', 'public/api/releases.schema.json'],
  ['docs/api/channels.schema.json', 'public/api/channels.schema.json'],
];

// User guide (SITE-003): the screenshots that docs/user pages show
// (../../screenshots/…), copied to src/generated/userdocs/ so that the build
// only sees and optimizes those, not the whole docs/screenshots tree.
const userDir = join(repo, 'docs/user');
const shots = new Set();
for (const lang of readdirSync(userDir).filter((d) => /^[a-z]{2}$/.test(d))) {
  for (const file of readdirSync(join(userDir, lang)).filter((f) => f.endsWith('.md'))) {
    const md = readFileSync(join(userDir, lang, file), 'utf8');
    for (const m of md.matchAll(/!\[[^\]]*\]\(\.\.\/\.\.\/screenshots\/([^)\s]+)/g)) shots.add(m[1]);
  }
}
for (const shot of shots) files.push([`docs/screenshots/${shot}`, `src/generated/userdocs/${shot}`]);

rmSync(join(site, 'src/generated'), { recursive: true, force: true });
rmSync(join(site, 'public'), { recursive: true, force: true });
for (const [from, to] of files) {
  mkdirSync(dirname(join(site, to)), { recursive: true });
  copyFileSync(join(repo, from), join(site, to));
}
console.log(`sync-assets: ${files.length} files`);
