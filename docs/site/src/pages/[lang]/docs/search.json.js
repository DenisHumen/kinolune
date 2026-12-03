// SPDX-License-Identifier: MPL-2.0
// Search index of the user guide (SITE-003): /<lang>/docs/search.json, one
// record per page intro and "## " section: p = page slug, t = page title,
// s = section heading, a = section anchor, x = section text.
import { locales } from '../../../i18n/strings.mjs';
import { searchIndex } from '../../../lib/userdocs.mjs';

export function getStaticPaths() {
  return locales.map((lang) => ({ params: { lang } }));
}

export async function GET({ params }) {
  return new Response(JSON.stringify(await searchIndex(params.lang)), {
    headers: { 'Content-Type': 'application/json' },
  });
}
