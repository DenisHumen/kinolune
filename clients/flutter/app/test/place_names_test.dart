// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';

void main() {
  test('BUG-437: a name the app gave follows the language', () {
    final all = [
      for (final locale in AppLocalizations.supportedLocales)
        lookupAppLocalizations(locale),
    ];
    for (final stored in all) {
      for (final shown in all) {
        expect(
          shown.placeName(stored.filesPersonalName),
          shown.filesPersonalName,
        );
        expect(
          shown.placeName(stored.filesStorageDevice),
          shown.filesStorageDevice,
        );
      }
    }
  });

  test('BUG-437: a name of the user stays', () {
    final uk = lookupAppLocalizations(const Locale('uk'));
    expect(uk.placeName('Отпуск'), 'Отпуск');
    expect(uk.placeName(''), '');
  });
}
