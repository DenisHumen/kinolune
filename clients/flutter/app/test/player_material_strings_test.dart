// SPDX-License-Identifier: MPL-2.0
//
// BUG-608: the app draws with material_ui, the player with
// flutter/material.dart. Each reads its own strings; the app gives both.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as sdk;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final (language, copy) in [
    ('en', 'Copy'),
    ('ru', 'Копировать'),
    ('uk', 'Копіювати'),
  ]) {
    testWidgets('the text of a playback error can be copied ($language)', (
      t,
    ) async {
      await t.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          home: const sdk.Material(
            child: Center(child: sdk.SelectableText('details')),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.longPress(find.text('details'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text(copy), findsOneWidget);
    });
  }
}
