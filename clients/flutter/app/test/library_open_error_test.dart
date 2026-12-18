// SPDX-License-Identifier: MPL-2.0
//
// BUG-078: a core database that exists but cannot be opened shows an error
// with «Повторить» and «Восстановить», not an empty library.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart' show LibraryRepairMode;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_open_error.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show LibraryError;
import 'package:pa_library/pa_library.dart' show LibraryOpenFailure;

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
      // Without a repair the button is not there.
      expect(find.byKey(const ValueKey('library-open-repair')), findsNothing);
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

    // LIB-030: another Kinolune process has the library open: close it
    // and try again; no repair under the running app.
    testWidgets('${ff.name}: open in another window', (t) async {
      var retries = 0;
      await t.pumpWidget(
        LibraryOpenErrorApp(
          formFactor: ff,
          reason: const LibraryOpenFailure(
            LibraryError(
              code: 'in_use',
              message: 'the library is open in another Kinolune process',
            ),
            attempts: 4,
          ),
          onRetry: () => retries++,
          onRepair: (_) async => fail('no repair under another app'),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.textContaining('already open in another Kinolune window'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('library-open-repair')), findsNothing);
      await t.tap(find.byKey(const ValueKey('library-open-retry')));
      await t.pump();
      expect(retries, 1);
    });

    testWidgets('${ff.name}: «Repair» asks first, repairs, opens again', (
      t,
    ) async {
      var retries = 0;
      final modes = <LibraryRepairMode>[];
      await t.pumpWidget(
        LibraryOpenErrorApp(
          formFactor: ff,
          reason: StateError('database disk image is malformed'),
          onRetry: () => retries++,
          onRepair: (mode) async => modes.add(mode),
        ),
      );
      await t.pumpAndSettle();
      final repair = find.byKey(const ValueKey('library-open-repair'));
      expect(find.text('Repair'), findsOneWidget);

      // Cancel: nothing happens.
      await t.tap(repair);
      await t.pumpAndSettle();
      expect(find.text('Repair the library?'), findsOneWidget);
      expect(find.textContaining('nothing is deleted'), findsOneWidget);
      // No copy from before an update: no rollback offered.
      expect(
        find.byKey(const ValueKey('library-repair-rollback')),
        findsNothing,
      );
      await t.tap(find.byKey(const ValueKey('library-repair-cancel')));
      await t.pumpAndSettle();
      expect(modes, isEmpty);
      expect(retries, 0);

      await t.tap(repair);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('library-repair-ok')));
      await t.pump();
      expect(modes, [LibraryRepairMode.rebuild]);
      expect(retries, 1, reason: 'opens the repaired library');
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('${ff.name}: the copy from before the update', (t) async {
      final modes = <LibraryRepairMode>[];
      await t.pumpWidget(
        LibraryOpenErrorApp(
          formFactor: ff,
          reason: StateError('migration failed'),
          onRetry: () {},
          onRepair: (mode) async => modes.add(mode),
          canRestorePreMigrationCopy: true,
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('library-open-repair')));
      await t.pumpAndSettle();
      expect(find.textContaining('changes since the update'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('library-repair-rollback')));
      await t.pump();
      expect(modes, [LibraryRepairMode.preMigrationCopy]);
    });

    testWidgets('${ff.name}: a failed repair says so and stays', (t) async {
      var retries = 0;
      await t.pumpWidget(
        LibraryOpenErrorApp(
          formFactor: ff,
          reason: StateError('database disk image is malformed'),
          onRetry: () => retries++,
          onRepair: (_) async => throw StateError('no readable schema'),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('library-open-repair')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('library-repair-ok')));
      await t.pumpAndSettle();
      expect(retries, 0);
      expect(
        find.byKey(const ValueKey('library-repair-failed')),
        findsOneWidget,
      );
      // Both actions are there again; the reason is under the details.
      expect(find.byKey(const ValueKey('library-open-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('library-open-repair')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('error-details')));
      await t.pumpAndSettle();
      expect(find.textContaining('no readable schema'), findsOneWidget);
    });
  }

  for (final (locale, title, button) in [
    ('ru', 'Восстановить медиатеку?', 'Восстановить'),
    ('uk', 'Відновити медіатеку?', 'Відновити'),
  ]) {
    testWidgets('$locale: «Repair» is translated', (t) async {
      t.platformDispatcher.localesTestValue = [Locale(locale)];
      addTearDown(t.platformDispatcher.clearLocalesTestValue);
      await t.pumpWidget(
        LibraryOpenErrorApp(
          formFactor: FormFactor.desktop,
          reason: StateError('x'),
          onRetry: () {},
          onRepair: (_) async {},
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('library-open-repair')));
      await t.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.text(button), findsWidgets);
    });
  }
}
