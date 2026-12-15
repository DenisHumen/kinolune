// SPDX-License-Identifier: MPL-2.0
// The original site (SITE-009). This Astro build is the old copy on GitHub
// Pages; the real site is kinolune.com (SITE-007, its own repository). Every
// page of this copy names kinolune.com as canonical, lists its language
// versions as hreflang alternates and sends visitors there, so that search
// engines index kinolune.com instead of the github.io copy. The Pages
// artifact still serves the APT/DNF repositories and the signed manifests;
// only the HTML pages redirect.

/** Origin of the original site, without a trailing slash. */
export const ORIGINAL = (process.env.SITE_ORIGINAL ?? 'https://kinolune.com').replace(/\/+$/, '');

/**
 * The kinolune.com page that matches a page of this copy. kinolune.com has
 * only the language landing pages (/, /uk/, /en/, /ru/), so docs, API and
 * other pages map to the landing page of their language.
 */
export function originalUrl(lang) {
  return lang ? `${ORIGINAL}/${lang}/` : `${ORIGINAL}/`;
}
