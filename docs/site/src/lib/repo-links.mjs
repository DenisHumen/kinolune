// SPDX-License-Identifier: MPL-2.0
// Markdown rendered from docs/ (DOC-004) links to other files of the
// repository with relative paths (../adr/0004-….md). On the site those would
// be broken links, so they point to the file on GitHub instead. Anchors,
// absolute URLs, site paths (/…) and mail links stay as they are.
const blob = 'https://github.com/DenisHumen/kinolune/blob/main/';

/** Rewrites relative href="…" in `html` rendered from the repository file `source`. */
export function repoLinks(html, source) {
  const dir = source.replace(/[^/]*$/, '');
  return html.replace(/(\shref=")([^"]*)(")/g, (all, pre, url, post) => {
    if (!url || /^(#|[a-z][a-z0-9+.-]*:|\/)/i.test(url)) return all;
    return pre + new URL(url.replace(/&amp;/g, '&'), blob + dir).href.replace(/&/g, '&amp;') + post;
  });
}
