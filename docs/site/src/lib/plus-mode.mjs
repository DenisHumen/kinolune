// SPDX-License-Identifier: MPL-2.0
// SUB-035 (ADR-0233): the mode of the Kinolune+ checkout, `SITE_PLUS_MODE`.
// Separate from plus.mjs so scripts/check.mjs can read the mode without
// evaluating the whole checkout configuration.

/** The modes of the checkout; anything else fails the build. */
export const plusModes = ['sandbox', 'live'];

/** `SITE_PLUS_MODE` of [env]: `sandbox` when unset. Throws on other values. */
export function plusMode(env = process.env) {
  const mode = (env.SITE_PLUS_MODE ?? '').trim() || 'sandbox';
  if (!plusModes.includes(mode)) {
    throw new Error(`SITE_PLUS_MODE must be one of ${plusModes.join(', ')} (got "${mode}")`);
  }
  return mode;
}
