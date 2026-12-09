// SPDX-License-Identifier: MPL-2.0
// Kinolune+ checkout on the site (SUB-010, ADR-0218): Paddle Billing as the
// merchant of record. SUB-035 (ADR-0233): two modes, chosen by the build.
//
//   SITE_PLUS=1          builds the checkout pages at all (the site's
//                        counterpart of the app's Kinolune+ visibility);
//                        without it there are none and nothing links there.
//   SITE_PLUS_MODE       `sandbox` (default: developers, CI, previews) or
//                        `live` (the published site, set by the owner).
//
// No key lives in the repository. The Paddle client-side token, the price
// ids and the price labels come from the build environment (repository
// variables of the site workflow, set by the owner, docs/dev/
// kinolune-plus-go-live.md). The token must match the mode: a sandbox build
// accepts only `test_…`, a live build only `live_…` — a live token cannot
// slip into a test build and a test token cannot reach the real site. A live
// build also fails without both price ids and labels: half-configured real
// payments are never published. A sandbox build without them still builds
// and says that payment is not set up.

/** The modes of the checkout; anything else fails the build. */
export const plusModes = ['sandbox', 'live'];

/** Paddle client-side token prefixes by mode (Paddle Billing). */
const tokenPattern = {
  sandbox: /^test_[A-Za-z0-9]+$/,
  live: /^live_[A-Za-z0-9]+$/,
};

/** Paddle.js v2 — loaded by the checkout page only when the user presses
 * "Pay", never on page load (the site has no third-party scripts otherwise;
 * scripts/check.mjs allows this origin on the checkout pages only). */
export const paddleJs = 'https://cdn.paddle.com/paddle/v2/paddle.js';

/** `SITE_PLUS_MODE` of [env]: `sandbox` when unset. Throws on other values. */
export function plusMode(env = process.env) {
  const mode = (env.SITE_PLUS_MODE ?? '').trim() || 'sandbox';
  if (!plusModes.includes(mode)) {
    throw new Error(`SITE_PLUS_MODE must be one of ${plusModes.join(', ')} (got "${mode}")`);
  }
  return mode;
}

/** The Paddle.js environment of [mode]. */
export const paddleEnvironmentOf = (mode) => (mode === 'live' ? 'production' : 'sandbox');

/** [token] checked against [mode]; '' when unset. Throws on a mismatch. */
export function clientToken(token, mode) {
  const t = (token ?? '').trim();
  if (!t) return '';
  if (!tokenPattern[mode].test(t)) {
    throw new Error(
      mode === 'live'
        ? 'PADDLE_CLIENT_TOKEN must be a Paddle live client-side token (live_…) when SITE_PLUS_MODE=live'
        : 'PADDLE_CLIENT_TOKEN must be a Paddle sandbox client-side token (test_…); live tokens need SITE_PLUS_MODE=live',
    );
  }
  return t;
}

function priceId(env, name) {
  const id = (env[name] ?? '').trim();
  if (id && !/^pri_[a-z0-9]+$/.test(id)) throw new Error(`${name} must be a Paddle price id (pri_…)`);
  return id;
}

/** What the checkout page needs, from [env]; empty strings = not set up.
 * Prices themselves live in Paddle (they change there without a release);
 * the labels only repeat them, and Paddle's overlay shows the final amount
 * with taxes. Annual first: Paddle's fixed fee per payment makes monthly
 * expensive (docs/research/04 §3.5). */
export function checkoutConfig(env = process.env) {
  const launched = env.SITE_PLUS === '1';
  const mode = plusMode(env);
  const plans = [
    { id: 'annual', price: launched ? priceId(env, 'PADDLE_PRICE_ANNUAL') : '', label: (env.PLUS_PRICE_ANNUAL ?? '').trim() },
    { id: 'monthly', price: launched ? priceId(env, 'PADDLE_PRICE_MONTHLY') : '', label: (env.PLUS_PRICE_MONTHLY ?? '').trim() },
  ];
  const token = launched ? clientToken(env.PADDLE_CLIENT_TOKEN, mode) : '';
  if (launched && mode === 'live') {
    const missing = [];
    if (!token) missing.push('PADDLE_CLIENT_TOKEN');
    for (const p of plans) {
      if (!p.price) missing.push(`PADDLE_PRICE_${p.id.toUpperCase()}`);
      if (!p.label) missing.push(`PLUS_PRICE_${p.id.toUpperCase()}`);
    }
    if (missing.length) throw new Error(`SITE_PLUS_MODE=live needs ${missing.join(', ')}`);
  }
  return { launched, mode, environment: paddleEnvironmentOf(mode), token, plans };
}

const config = checkoutConfig();

/** Whether the checkout pages are built (SITE_PLUS=1). */
export const plusLaunched = config.launched;

/** What the checkout page needs; empty strings = not set up. */
export const checkout = config;
