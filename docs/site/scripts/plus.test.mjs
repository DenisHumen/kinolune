// SPDX-License-Identifier: MPL-2.0
// SUB-035 (ADR-0233): sandbox and live modes of the Kinolune+ checkout.
//   cd docs/site && npm test
// Token values here are made up: they only have the shape of Paddle's.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { checkoutConfig, clientToken, plusMode } from '../src/lib/plus.mjs';
import { checkoutModeErrors } from './plus-check.mjs';

const sandboxToken = 'test_0000000000000000000000000000';
const liveToken = 'live_0000000000000000000000000000';
const prices = {
  PADDLE_PRICE_ANNUAL: 'pri_annual0example',
  PADDLE_PRICE_MONTHLY: 'pri_monthly0example',
  PLUS_PRICE_ANNUAL: '$19.99',
  PLUS_PRICE_MONTHLY: '$1.99',
};

test('the mode is sandbox unless the build says live', () => {
  assert.equal(plusMode({}), 'sandbox');
  assert.equal(plusMode({ SITE_PLUS_MODE: '' }), 'sandbox');
  assert.equal(plusMode({ SITE_PLUS_MODE: 'sandbox' }), 'sandbox');
  assert.equal(plusMode({ SITE_PLUS_MODE: 'live' }), 'live');
  assert.throws(() => plusMode({ SITE_PLUS_MODE: 'production' }), /SITE_PLUS_MODE/);
  assert.throws(() => plusMode({ SITE_PLUS_MODE: 'LIVE' }), /SITE_PLUS_MODE/);
});

test('a sandbox build accepts a test token and refuses a live one', () => {
  assert.equal(clientToken(sandboxToken, 'sandbox'), sandboxToken);
  assert.equal(clientToken('', 'sandbox'), '');
  assert.throws(() => clientToken(liveToken, 'sandbox'), /sandbox client-side token/);
  assert.throws(() => clientToken('abc', 'sandbox'), /test_/);
  assert.throws(
    () => checkoutConfig({ SITE_PLUS: '1', PADDLE_CLIENT_TOKEN: liveToken, ...prices }),
    /SITE_PLUS_MODE=live/,
  );
});

test('a live build accepts a live token and refuses a test one', () => {
  assert.equal(clientToken(liveToken, 'live'), liveToken);
  assert.throws(() => clientToken(sandboxToken, 'live'), /live client-side token/);
  assert.throws(
    () => checkoutConfig({ SITE_PLUS: '1', SITE_PLUS_MODE: 'live', PADDLE_CLIENT_TOKEN: sandboxToken, ...prices }),
    /live_/,
  );
});

test('a live build needs the token, both price ids and both labels', () => {
  const ok = checkoutConfig({ SITE_PLUS: '1', SITE_PLUS_MODE: 'live', PADDLE_CLIENT_TOKEN: liveToken, ...prices });
  assert.equal(ok.mode, 'live');
  assert.equal(ok.environment, 'production');
  assert.equal(ok.token, liveToken);
  assert.deepEqual(ok.plans.map((p) => [p.id, p.price, p.label]), [
    ['annual', 'pri_annual0example', '$19.99'],
    ['monthly', 'pri_monthly0example', '$1.99'],
  ]);
  for (const drop of ['PADDLE_PRICE_ANNUAL', 'PADDLE_PRICE_MONTHLY', 'PLUS_PRICE_ANNUAL', 'PLUS_PRICE_MONTHLY']) {
    const env = { SITE_PLUS: '1', SITE_PLUS_MODE: 'live', PADDLE_CLIENT_TOKEN: liveToken, ...prices, [drop]: '' };
    assert.throws(() => checkoutConfig(env), new RegExp(drop));
  }
  assert.throws(() => checkoutConfig({ SITE_PLUS: '1', SITE_PLUS_MODE: 'live', ...prices }), /PADDLE_CLIENT_TOKEN/);
});

test('a sandbox build without settings still builds and is not set up', () => {
  const c = checkoutConfig({ SITE_PLUS: '1' });
  assert.equal(c.environment, 'sandbox');
  assert.equal(c.token, '');
  assert.ok(c.plans.every((p) => p.price === '' && p.label === ''));
});

test('no price is hard-coded: labels come only from the build', () => {
  const c = checkoutConfig({ SITE_PLUS: '1', PADDLE_CLIENT_TOKEN: sandboxToken });
  assert.ok(c.plans.every((p) => p.label === ''));
});

test('without SITE_PLUS nothing is read, whatever the mode', () => {
  const c = checkoutConfig({ SITE_PLUS_MODE: 'live', PADDLE_CLIENT_TOKEN: 'garbage' });
  assert.equal(c.launched, false);
  assert.equal(c.token, '');
});

test('a price id must look like Paddle\'s', () => {
  assert.throws(
    () => checkoutConfig({ SITE_PLUS: '1', PADDLE_PRICE_ANNUAL: 'annual' }),
    /PADDLE_PRICE_ANNUAL/,
  );
});

const page = ({ env, mode, token, badge, guard = true }) =>
  `<section id="checkout" data-env="${env}" data-mode="${mode}" data-token="${token}">` +
  (badge ? '<p class="badge" id="plus-sandbox">Test mode</p>' : '') +
  (guard ? '<template id="msg-wrong-mode">Other mode</template>' : '') +
  '</section>';

test('the built page check passes a consistent page in both modes', () => {
  assert.deepEqual(checkoutModeErrors(page({ env: 'sandbox', mode: 'sandbox', token: sandboxToken, badge: true }), 'sandbox'), []);
  assert.deepEqual(checkoutModeErrors(page({ env: 'sandbox', mode: 'sandbox', token: '', badge: true }), 'sandbox'), []);
  assert.deepEqual(checkoutModeErrors(page({ env: 'production', mode: 'live', token: liveToken, badge: false }), 'live'), []);
});

test('the built page check catches a token or badge of the wrong mode', () => {
  assert.ok(checkoutModeErrors(page({ env: 'sandbox', mode: 'sandbox', token: liveToken, badge: true }), 'sandbox').length);
  assert.ok(checkoutModeErrors(page({ env: 'production', mode: 'live', token: sandboxToken, badge: false }), 'live').length);
  assert.ok(checkoutModeErrors(page({ env: 'production', mode: 'live', token: liveToken, badge: true }), 'live').length);
  assert.ok(checkoutModeErrors(page({ env: 'sandbox', mode: 'sandbox', token: sandboxToken, badge: true }), 'live').length);
  assert.ok(checkoutModeErrors(page({ env: 'sandbox', mode: 'live', token: liveToken, badge: false }), 'live').length);
});

test('the built page check requires the app/site mode guard', () => {
  assert.ok(
    checkoutModeErrors(page({ env: 'sandbox', mode: 'sandbox', token: '', badge: true, guard: false }), 'sandbox')
      .some((e) => /mode guard/.test(e)),
  );
});
