// SPDX-License-Identifier: MPL-2.0
//
// LEGAL-008 (ADR-0208, docs/adr/0208-store-payments-policy.md and
// docs/legal/store-donations.md): where a build may
// take money. App Store (3.1.1, 3.1.1(a)), Google Play (Payments policy)
// and Microsoft Store (10.8) builds — the `store` flavor — never link to a
// page where the user can pay: no donation links, no "support us on the
// site", no web checkout of Kinolune+. Money in a store build goes only
// through the store's own billing, and when that billing is not available
// the payment is simply not offered: there is no fallback to the web.
//
// The `full` flavor (GitHub Releases, F-Droid, Flathub…) has no store
// billing and uses the web: donation links in About and, after M13, the
// Kinolune+ checkout on the site.
//
// Every paid or donation UI asks this file; nothing else checks the flavor
// for payments. Whether a feature is paid is decided by the core's
// `Entitlements` (SUB-002), not here.

import 'flavor.dart';

/// How a payment may be offered in this build.
enum PaymentChannel {
  /// Not offered at all: no button, no link, no text about paying.
  none,

  /// The store's own in-app purchase (StoreKit 2, Play Billing,
  /// Microsoft Store in-product purchase).
  storeBilling,

  /// A link to the web (donation platforms, the site's checkout).
  web,
}

/// The payment rules of this build (ADR-0208).
abstract final class StorePayments {
  /// Whether the build may show links to donation platforms or to any page
  /// whose purpose is to take a payment. False in the store flavor.
  static const externalPaymentLinks = AppFlavor.donationLinks;

  /// Whether a gift code of ours may be typed in (SUB-028). A store wants
  /// what is paid for to be opened by its own means alone (App Review 3.1.1);
  /// a code redeemed on another device works here too, through the account.
  static const giftCodes = externalPaymentLinks;

  /// One-time IAP tips in store builds (PKG-015). Off until the owner
  /// decides to enable them (ADR-0011 item 2: no donations in the first
  /// store releases).
  static const storeTipsEnabled = false;

  /// How the Kinolune+ subscription (ADR-0136) may be bought.
  /// [storeBillingAvailable] — the store's billing works on this device
  /// (signed in, purchases allowed, product loaded).
  static PaymentChannel plusPurchase({required bool storeBillingAvailable}) =>
      _channel(
        enabledInStore: true,
        storeBillingAvailable: storeBillingAvailable,
      );

  /// How a tip may be offered (PKG-015). Full builds use the donation links
  /// in About instead, so they have no tip button.
  static PaymentChannel tip({required bool storeBillingAvailable}) {
    if (AppFlavor.isFull) return PaymentChannel.none;
    return _channel(
      enabledInStore: storeTipsEnabled,
      storeBillingAvailable: storeBillingAvailable,
    );
  }

  static PaymentChannel _channel({
    required bool enabledInStore,
    required bool storeBillingAvailable,
  }) {
    if (externalPaymentLinks) return PaymentChannel.web;
    if (enabledInStore && storeBillingAvailable) {
      return PaymentChannel.storeBilling;
    }
    // Never fall back to the web in a store build.
    return PaymentChannel.none;
  }
}
