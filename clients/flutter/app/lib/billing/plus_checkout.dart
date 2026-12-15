// SPDX-License-Identifier: MPL-2.0
//
// SUB-010 (ADR-0218, docs/adr/0218-paddle-web-checkout.md): the full build
// buys the subscription on the site, where Paddle Billing (merchant of
// record) takes the payment. The app only opens the site's checkout page in
// the browser and hands it a one-time account-link token; it never sees a
// card, a price or a Paddle key. Store builds never get here: they buy
// through the store's billing (ADR-0208, `StorePayments`), and every line
// below the flavor check is dropped from them by the AOT compiler
// (tools/flavor/full-only-patterns.txt has the page path).
//
// The token comes from our backend (SUB-024) for the signed-in cloud
// account: opaque, random, single-use, short-lived. It travels in the URL
// fragment, which the browser sends neither to the site's host nor in a
// Referer, and the page passes it to Paddle as `custom_data`; the backend
// maps Paddle's webhook back to the account by it (the ADR describes the
// mapping).
//
// SUB-035 (ADR-0233): the fragment also carries the build's payment mode
// (`mode=sandbox|live`). The site is published in one mode only; the page
// refuses to open Paddle when the app's mode differs, so a sandbox build
// (dev, CI, an old test release) never reaches live payments on a live
// site with a link token its test backend issued, and a live build never
// pays on a sandbox page.

import '../branding.dart';
import '../plus/plus_availability.dart';
import '../store_payments.dart';

/// The plan the checkout page preselects; the user can switch it there.
/// Annual first: Paddle's fixed fee per payment makes monthly expensive
/// (docs/research/04 §3.5).
enum PlusPlan { annual, monthly }

/// Asks our backend for a one-time account-link token of the signed-in
/// cloud account. Null — no account, offline, or the backend refused.
typedef CheckoutLinkIssuer = Future<String?> Function();

/// The issuer the app uses. Null until SUB-010 brings the cloud account
/// sign-in: then the "get" button is not shown at all.
CheckoutLinkIssuer? plusCheckoutLinkIssuer;

/// Languages the site has (docs/site/src/i18n/strings.mjs `locales`).
const plusCheckoutLanguages = ['uk', 'en', 'ru'];

/// Base64url, as the backend issues it (at least 128 random bits).
final _linkToken = RegExp(r'^[A-Za-z0-9_-]{22,128}$');

/// Whether this build may offer the web checkout at all.
bool get plusWebCheckoutAllowed =>
    StorePayments.externalPaymentLinks &&
    StorePayments.plusPurchase(storeBillingAvailable: false) ==
        PaymentChannel.web;

/// The site's checkout page for [linkToken] in [languageCode] (English when
/// the site has no such language). Null in store builds and for a token
/// that is not one the backend issues.
Uri? plusCheckoutUri({
  required String linkToken,
  required String languageCode,
  PlusPlan plan = PlusPlan.annual,
  PlusMode? mode,
}) {
  if (!StorePayments.externalPaymentLinks) return null;
  if (!plusWebCheckoutAllowed || !_linkToken.hasMatch(linkToken)) return null;
  final lang = plusCheckoutLanguages.contains(languageCode)
      ? languageCode
      : 'en';
  return Uri.parse('$kPlusCheckoutSite/$lang/$kPlusCheckoutPath').replace(
    fragment: Uri(
      queryParameters: {
        'plan': plan.name,
        'mode': (mode ?? plusModeOf(kPlusModeDefine)).name,
        'link': linkToken,
      },
    ).query,
  );
}
