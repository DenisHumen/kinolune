// SPDX-License-Identifier: MPL-2.0

import 'package:pa_purchases/pa_purchases.dart';
import 'package:pa_store_billing/pa_store_billing.dart';
import 'package:test/test.dart';

void main() {
  test('the default variant has no store billing, whatever the keys', () {
    // Same signature as the RevenueCat variant (checked there too).
    const StoreBillingFactory factory = createStoreBilling;
    expect(factory(const StoreBillingConfig()), isNull);
    expect(
      factory(
        const StoreBillingConfig(appleApiKey: 'appl_x', googleApiKey: 'goog_x'),
      ),
      isNull,
    );
    expect(storeBillingVariant, 'none');
  });
}
