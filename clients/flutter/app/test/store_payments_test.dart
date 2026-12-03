// SPDX-License-Identifier: MPL-2.0
// LEGAL-008: payment channels per flavor. Runs in both flavors:
//   flutter test test/store_payments_test.dart
//   flutter test test/store_payments_test.dart --dart-define=KINOLUNE_FLAVOR=full

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/store_payments.dart';

void main() {
  test('store builds never link to a payment page', () {
    if (AppFlavor.isFull) {
      expect(StorePayments.externalPaymentLinks, isTrue);
    } else {
      expect(StorePayments.externalPaymentLinks, isFalse);
      for (final billing in [true, false]) {
        expect(
          StorePayments.plusPurchase(storeBillingAvailable: billing),
          isNot(PaymentChannel.web),
        );
        expect(
          StorePayments.tip(storeBillingAvailable: billing),
          isNot(PaymentChannel.web),
        );
      }
    }
  });

  test('Kinolune+ goes through store billing, or is not offered', () {
    final withBilling = StorePayments.plusPurchase(storeBillingAvailable: true);
    final without = StorePayments.plusPurchase(storeBillingAvailable: false);
    if (AppFlavor.isFull) {
      expect(withBilling, PaymentChannel.web);
      expect(without, PaymentChannel.web);
    } else {
      expect(withBilling, PaymentChannel.storeBilling);
      expect(without, PaymentChannel.none);
    }
  });

  test('tips are off until the owner enables them (ADR-0011)', () {
    expect(StorePayments.storeTipsEnabled, isFalse);
    for (final billing in [true, false]) {
      expect(
        StorePayments.tip(storeBillingAvailable: billing),
        PaymentChannel.none,
      );
    }
  });

  test('payment URLs live only in branding.dart', () {
    // Donation links (kDonationLinks, shown behind AppFlavor.donationLinks)
    // are the only payment URLs in the app; a new one elsewhere must go
    // through StorePayments and be added here on purpose.
    final lib = Directory('lib');
    final offenders = <String>[];
    final pattern = RegExp(
      r'(github\.com/sponsors|opencollective\.com|liberapay\.com|ko-fi\.com|'
      r'patreon\.com|paypal\.(com|me)|buymeacoffee\.com|/checkout)',
    );
    for (final file in lib.listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      if (file.uri.pathSegments.last == 'branding.dart') continue;
      if (pattern.hasMatch(file.readAsStringSync())) offenders.add(file.path);
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'payment URLs belong in branding.dart behind '
          'AppFlavor.donationLinks or StorePayments',
    );
  });
}
