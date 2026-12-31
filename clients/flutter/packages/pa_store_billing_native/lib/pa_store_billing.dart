// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-0220): the store variant of `pa_store_billing` that asks the
// store itself. Linked only into store release builds (pubspec_overrides.yaml,
// docs/dev/store-purchases.md); the default variant in ../pa_store_billing has
// no billing at all.

import 'package:flutter/foundation.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'src/store_kit.dart';
import 'src/store_kit_backend.dart';

export 'src/store_kit_backend.dart' show PlusProducts, StoreKitBackend;

/// The store billing of this platform, or null where there is none. Needs no
/// key: [config] is for the variants that go through a service.
PurchaseBackend? createStoreBilling(StoreBillingConfig config) =>
    createStoreBillingFor(defaultTargetPlatform, config, web: kIsWeb);

@visibleForTesting
PurchaseBackend? createStoreBillingFor(
  TargetPlatform platform,
  StoreBillingConfig config, {
  bool web = false,
}) =>
    !web && (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS)
    ? StoreKitBackend(const PluginStoreKit())
    : null;

/// Which variant this is, for diagnostics.
const storeBillingVariant = 'native';
