// SPDX-License-Identifier: MPL-2.0
// User guide on the site (SITE-003): docs/user/<lang>/NN-slug.md rendered
// at build time as /<lang>/docs/<slug>/. The Markdown in the repository is
// the single source; the site only shows it.
//
// - A page missing in a locale falls back to another language with a note
//   (Ukrainian falls back to English, not Russian).
// - Links between guide files (02-sources.md#x, ../en/10-devices.md) become
//   site links; other relative links point to the file on GitHub.
// - Screenshots (../../screenshots/…) go through Astro's image pipeline
//   (WebP, drawings stay SVG; width and height set), like any image of the site.
// - The search index is plain JSON built here (one record per section), read
//   by a small inline script on /<lang>/docs/: no third-party search service.
import { getImage } from 'astro:assets';
import { getCollection, render } from 'astro:content';
import { repoLinks } from './repo-links.mjs';

/** Source languages to try for each site locale, in order. */
export const fallbacks = { uk: ['uk', 'en'], en: ['en', 'ru'], ru: ['ru', 'en'] };

const fileRe = /^([a-z]{2})\/(\d+)-([a-z0-9-]+)$/;

/** All guide entries, parsed: { lang, order, slug, entry }. */
async function entries() {
  const all = await getCollection('userdocs');
  return all
    .map((entry) => {
      const m = fileRe.exec(entry.id);
      if (!m) throw new Error(`docs/user: unexpected file name ${entry.id}.md (want <lang>/NN-slug.md)`);
      return { lang: m[1], order: Number(m[2]), slug: m[3], entry };
    })
    .sort((a, b) => a.order - b.order);
}

let cache;

/** Pages of the guide for a site locale: one per slug, with its fallback. */
export async function guide(lang) {
  cache ??= entries();
  const all = await cache;
  const slugs = [...new Map(all.map((d) => [d.slug, d.order])).entries()].sort((a, b) => a[1] - b[1]);
  const pages = [];
  for (const [slug] of slugs) {
    const doc = fallbacks[lang].map((l) => all.find((d) => d.slug === slug && d.lang === l)).find(Boolean);
    if (doc) pages.push(doc);
  }
  return Promise.all(pages.map((d) => renderDoc(lang, d)));
}

/** Site path of a guide page. */
export const docPath = (lang, slug) => `${lang}/docs/${slug}/`;

async function renderDoc(lang, doc) {
  const { headings } = await render(doc.entry);
  const source = `docs/user/${doc.entry.id}.md`;
  const raw = doc.entry.rendered?.html ?? '';
  if (!raw) throw new Error(`${source} rendered empty`);
  const title = headings.find((h) => h.depth === 1)?.text;
  if (!title) throw new Error(`${source} has no "# " title`);
  // Drop the Markdown title: the page renders its own <h1>.
  const body = raw.replace(/<h1\b[^>]*>[\s\S]*?<\/h1>/, '');
  return {
    slug: doc.slug,
    lang: doc.lang,
    fallback: doc.lang !== lang,
    title,
    source,
    headings: headings.filter((h) => h.depth === 2),
    html: repoLinks(guideLinks(await images(body, source), lang, doc.lang), source),
  };
}

// The screenshots the guide shows, copied by scripts/sync-assets.mjs.
const screenshots = import.meta.glob('../generated/userdocs/**/*.{png,jpg,jpeg,webp,svg}', { import: 'default' });

const escapeAttr = (s) => String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;');

/**
 * Astro leaves the Markdown images of a collection entry as placeholders
 * (<img __ASTRO_IMAGE_="{…}">) for its <Content /> component; this page
 * post-processes the HTML, so it resolves them itself.
 */
async function images(html, source) {
  const found = [...html.matchAll(/<img __ASTRO_IMAGE_="([^"]*)"\s*\/?>/g)];
  let out = html;
  for (const m of found) {
    const props = JSON.parse(m[1].replace(/&quot;/g, '"').replace(/&amp;/g, '&'));
    // docs/user/<lang>/x.md -> ../../screenshots/… is docs/screenshots/…
    const path = new URL(props.src, `file:///${source}`).pathname;
    const key = path.replace(/^\/docs\/screenshots\//, '../generated/userdocs/');
    const load = screenshots[key];
    if (!load) throw new Error(`${source}: image ${props.src} is not under docs/screenshots`);
    // The drawings of the step-by-step guides (DOC-011) stay vectors.
    const img = await getImage({ src: await load(), format: key.endsWith('.svg') ? 'svg' : 'webp' });
    const { width, height } = img.attributes;
    out = out.replace(
      m[0],
      `<img src="${img.src}" alt="${escapeAttr(props.alt ?? '')}"${props.title ? ` title="${escapeAttr(props.title)}"` : ''} width="${width}" height="${height}" loading="lazy" decoding="async">`,
    );
  }
  return out;
}

/**
 * Rewrites links between guide files to site pages. `NN-slug.md` in the same
 * folder keeps the page's locale; `../xx/NN-slug.md` goes to that language's
 * page when the site has the locale.
 */
function guideLinks(html, lang, docLang) {
  return html.replace(/(\shref=")([^"]*)(")/g, (all, pre, url, post) => {
    const m = /^(?:\.\.\/([a-z]{2})\/)?\d+-([a-z0-9-]+)\.md(#.*)?$/.exec(url);
    if (!m) return all;
    const target = m[1] && m[1] !== docLang ? m[1] : lang;
    if (!fallbacks[target]) return all;
    const anchor = m[3] ? '#' + decodeURIComponent(m[3].slice(1)) : '';
    return `${pre}${import.meta.env.BASE_URL.replace(/\/?$/, '/')}${docPath(target, m[2])}${anchor}${post}`;
  });
}

const text = (html) =>
  html
    .replace(/<(script|style)\b[\s\S]*?<\/\1>/g, ' ')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&nbsp;/g, ' ')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#(x?)([0-9a-f]+);/gi, (_, x, n) => String.fromCodePoint(parseInt(n, x ? 16 : 10)))
    .replace(/&amp;/g, '&')
    .replace(/\s+/g, ' ')
    .trim();

/** Search records for a locale: one per page intro and per "## " section. */
export async function searchIndex(lang) {
  const out = [];
  for (const page of await guide(lang)) {
    const parts = page.html.split(/(?=<h2\b)/);
    for (const part of parts) {
      const h = /^<h2\b[^>]*\sid="([^"]+)"[^>]*>([\s\S]*?)<\/h2>/.exec(part);
      const body = h ? part.slice(h[0].length) : part;
      out.push({
        p: page.slug,
        t: page.title,
        s: h ? text(h[2]) : '',
        a: h ? h[1] : '',
        x: text(body).slice(0, 4000),
      });
    }
  }
  return out;
}
