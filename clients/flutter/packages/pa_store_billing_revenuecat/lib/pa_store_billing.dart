// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-NNNN): the store variant of `pa_store_billing` — App Store
// and Google Play through RevenueCat. Linked only into store release builds
// (pubspec_overrides.yaml, docs/dev/store-purchases.md); the default
// variant in ../pa_store_billing has no billing at all.

import 'package:flutter/foundation.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'src/revenuecat_backend.dart';

export 'src/revenuecat_backend.dart' show RevenueCatBackend;

/// The store billing of this platform, or null where there is no store
/// billing (desktops other than macOS, the web) or no key for it.
PurchaseBackend? createStoreBilling(StoreBillingConfig config) =>
    createStoreBillingFor(defaultTargetPlatform, config, web: kIsWeb);

@visibleForTesting
PurchaseBackend? createStoreBillingFor(
  TargetPlatform platform,
  StoreBillingConfig config, {
  bool web = false,
}) {
  if (web) return null;
  final (store, key) = switch (platform) {
    TargetPlatform.iOS ||
    TargetPlatform.macOS => (BillingStore.appStore, config.appleApiKey),
    TargetPlatform.android => (BillingStore.playStore, config.googleApiKey),
    _ => (null, ''),
  };
  if (store == null || key.isEmpty) return null;
  return RevenueCatBackend(
    store: store,
    apiKey: key,
    entitlementId: config.entitlementId,
  );
}

/// Which variant this is ("none" or "revenuecat"), for diagnostics.
const storeBillingVariant = 'revenuecat';
