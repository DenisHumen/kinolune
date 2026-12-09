// SPDX-License-Identifier: MPL-2.0
// SUB-035 (ADR-0233): the built Kinolune+ checkout page must match the
// mode it was built for. Used by check.mjs after `npm run build`, tested in
// plus.test.mjs. A second line of defence behind src/lib/plus.mjs, which
// already refuses a token of the wrong mode while building.

const attr = (html, name) => html.match(new RegExp(`${name}="([^"]*)"`))?.[1] ?? '';

/** What is wrong with the checkout [html] for [mode] (empty = fine). */
export function checkoutModeErrors(html, mode) {
  const errors = [];
  const env = attr(html, 'data-env');
  const pageMode = attr(html, 'data-mode');
  const token = attr(html, 'data-token');
  const badge = html.includes('id="plus-sandbox"');
  if (!html.includes('id="msg-wrong-mode"')) errors.push('page lacks the app/site mode guard (msg-wrong-mode)');
  if (pageMode !== mode) errors.push(`built for mode "${pageMode}", expected "${mode}"`);
  if (mode === 'live') {
    if (env !== 'production') errors.push(`live page must use Paddle production (data-env="${env}")`);
    if (!token.startsWith('live_')) errors.push('live page needs a live_ client token');
    if (badge) errors.push('live page must not say "test mode"');
  } else {
    if (env !== 'sandbox') errors.push(`sandbox page must use Paddle sandbox (data-env="${env}")`);
    if (token && !token.startsWith('test_')) errors.push('sandbox page carries a non-test client token');
    if (!badge) errors.push('sandbox page must say "test mode"');
  }
  return errors;
}
