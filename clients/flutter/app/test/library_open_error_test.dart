// SPDX-License-Identifier: MPL-2.0
//
// BUG-078: a core database that exists but cannot be opened shows an error
// with «Повторить», not an empty library.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_open_error.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final ff in FormFactor.values) {
    testWidgets('${ff.name}: the cause and «Try again»', (t) async {
      var retries = 0;
      await t.pumpWidget(
        LibraryOpenErrorApp(
          formFactor: ff,
          reason: StateError('database is locked'),
          onRetry: () => retries++,
        ),
      );
      await t.pumpAndSettle();
      expect(find.text("Couldn't open the library"), findsOneWidget);
      // The technical cause is folded under the details.
      await t.tap(find.byKey(const ValueKey('error-details')));
      await t.pumpAndSettle();
      expect(find.textContaining('database is locked'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('library-open-retry')));
      await t.pump();
      expect(retries, 1);
      // Busy until the app replaces the screen: no second press.
      expect(find.byKey(const ValueKey('library-open-retry')), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });
  }
}
