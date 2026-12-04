// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-0220): the default `pa_store_billing` — no store billing.
// Full builds (GitHub Releases, F-Droid, Flathub), tests and development
// builds use it, so no store SDK (Play Billing, StoreKit glue) reaches
// them. Store release builds override this package with
// ../pa_store_billing_revenuecat, which exports the same function.

import 'package:pa_purchases/pa_purchases.dart';

/// The store billing of this build: none in this variant.
PurchaseBackend? createStoreBilling(StoreBillingConfig config) => null;

/// Which variant this is ("none" or "revenuecat"), for diagnostics.
const storeBillingVariant = 'none';
