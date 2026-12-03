// SPDX-License-Identifier: MPL-2.0
// Kinolune+ checkout on the site (SUB-010, ADR-NNNN): Paddle Billing as the
// merchant of record, SANDBOX only for now.
//
// Hidden: the checkout pages are built only with SITE_PLUS=1, the site's
// counterpart of the app's `kKinolunePlusLaunched`. Nothing links to them.
//
// No key lives in the repository. The Paddle client-side token and the
// price ids come from the build environment (repository variables of the
// site workflow, set by the owner); without them the page builds and says
// that payment is not set up. Only sandbox tokens (`test_…`) are accepted:
// a live token fails the build until the owner switches the environment on
// purpose in this file.

const env = process.env;

/** Paddle environment. Only 'sandbox' until the owner launches Kinolune+. */
export const paddleEnvironment = 'sandbox';

/** Paddle.js v2 — loaded by the checkout page only when the user presses
 * "Pay", never on page load (the site has no third-party scripts otherwise;
 * scripts/check.mjs allows this origin on the checkout pages only). */
export const paddleJs = 'https://cdn.paddle.com/paddle/v2/paddle.js';

function clientToken() {
  const token = (env.PADDLE_CLIENT_TOKEN ?? '').trim();
  if (!token) return '';
  if (paddleEnvironment === 'sandbox' && !/^test_[A-Za-z0-9]+$/.test(token)) {
    throw new Error('PADDLE_CLIENT_TOKEN must be a Paddle sandbox client-side token (test_…)');
  }
  return token;
}

function priceId(name) {
  const id = (env[name] ?? '').trim();
  if (id && !/^pri_[a-z0-9]+$/.test(id)) throw new Error(`${name} must be a Paddle price id (pri_…)`);
  return id;
}

/** Whether the hidden checkout pages are built (SITE_PLUS=1). */
export const plusLaunched = env.SITE_PLUS === '1';

/** What the checkout page needs; empty strings = not set up. */
export const checkout = {
  environment: paddleEnvironment,
  token: plusLaunched ? clientToken() : '',
  // Annual first: Paddle's fixed fee per payment makes monthly expensive
  // (docs/research/04 §3.5). Prices are shown as configured; Paddle's
  // overlay shows the final amount with taxes. Owner 2026-12-03: $1.99 a
  // month for now, the annual price is to be decided.
  plans: [
    { id: 'annual', price: plusLaunched ? priceId('PADDLE_PRICE_ANNUAL') : '', label: env.PLUS_PRICE_ANNUAL ?? '' },
    { id: 'monthly', price: plusLaunched ? priceId('PADDLE_PRICE_MONTHLY') : '', label: env.PLUS_PRICE_MONTHLY ?? '$1.99' },
  ],
};
