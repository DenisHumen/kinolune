// SPDX-License-Identifier: MPL-2.0
//
// BUG-078: a core database that exists but cannot be opened shows an error
// with «Повторить» and «Восстановить», not an empty library.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart' show LibraryRepairMode;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_open_error.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show LibraryError;
import 'package:pa_library/pa_library.dart' show LibraryOpenFailure;

/// The ring of the main action turns on a TV: frames, not «until it stands».
Future<void> _still(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _details(WidgetTester t) async {
  final f = find.byKey(const ValueKey('error-details'));
  await t.ensureVisible(f);
  await _still(t);
  await t.tap(f);
  await _still(t);
}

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
      await _still(t);
      expect(find.text("Couldn't open the library"), findsOneWidget);
      // Without a repair the button is not there.
      expect(find.byKey(const ValueKey('library-open-repair')), findsNothing);
      // The technical cause is folded under the details.
      await _details(t);
      expect(find.textContaining('database is locked'), findsOneWidget);

      await t.ensureVisible(find.byKey(const ValueKey('library-open-retry')));
      await _still(t);
      await t.tap(find.byKey(const ValueKey('library-open-retry')));
      await t.pump();
      expect(retries, 1);
      // Busy until the app replaces the screen: no second press.
      final again = t.widget<KButton>(
        find.byKey(const ValueKey('library-open-retry')),
      );
      expect(again.busy, isTrue);
      expect(again.onPressed, isNull);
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
      await _still(t);
      expect(
        find.textContaining('already open in another Kinolune window'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('library-open-repair')), findsNothing);
      await t.tap(find.byKey(const ValueKey('library-open-retry')));
      await t.pump();
      expect(retries, 1);
    });

    // BUG-399: the library is sound; the words say what is in the way.
    for (final (code, text) in [
      ('no_space', 'The device is out of space'),
      ('busy', 'try again in a minute'),
    ]) {
      testWidgets('${ff.name}: $code is not damage', (t) async {
        var retries = 0;
        await t.pumpWidget(
          LibraryOpenErrorApp(
            formFactor: ff,
            reason: LibraryError(code: code, message: 'sqlite: x'),
            onRetry: () => retries++,
            onRepair: (_) async => fail('nothing to repair'),
          ),
        );
        await _still(t);
        expect(find.textContaining(text), findsOneWidget);
        expect(find.byKey(const ValueKey('library-open-repair')), findsNothing);
        await t.tap(find.byKey(const ValueKey('library-open-retry')));
        await t.pump();
        expect(retries, 1);
      });
    }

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
      await _still(t);
      final repair = find.byKey(const ValueKey('library-open-repair'));
      expect(find.text('Repair'), findsOneWidget);

      // Cancel: nothing happens.
      await t.tap(repair);
      await _still(t);
      expect(find.text('Repair the library?'), findsOneWidget);
      expect(find.textContaining('nothing is deleted'), findsOneWidget);
      // No copy from before an update: no rollback offered.
      expect(
        find.byKey(const ValueKey('library-repair-rollback')),
        findsNothing,
      );
      await t.tap(find.byKey(const ValueKey('library-repair-cancel')));
      await _still(t);
      expect(modes, isEmpty);
      expect(retries, 0);

      await t.tap(repair);
      await _still(t);
      await t.tap(find.byKey(const ValueKey('library-repair-ok')));
      await t.pump();
      expect(modes, [LibraryRepairMode.rebuild]);
      expect(retries, 1, reason: 'opens the repaired library');
      final again = t.widget<KButton>(
        find.byKey(const ValueKey('library-open-retry')),
      );
      expect(again.busy, isTrue);
      expect(again.onPressed, isNull);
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
      await _still(t);
      await t.tap(find.byKey(const ValueKey('library-open-repair')));
      await _still(t);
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
      await _still(t);
      await t.tap(find.byKey(const ValueKey('library-open-repair')));
      await _still(t);
      await t.tap(find.byKey(const ValueKey('library-repair-ok')));
      await _still(t);
      expect(retries, 0);
      expect(
        find.byKey(const ValueKey('library-repair-failed')),
        findsOneWidget,
      );
      // Both actions are there again; the reason is under the details.
      expect(find.byKey(const ValueKey('library-open-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('library-open-repair')), findsOneWidget);
      await _details(t);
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
      await _still(t);
      await t.tap(find.byKey(const ValueKey('library-open-repair')));
      await _still(t);
      expect(find.text(title), findsOneWidget);
      expect(find.text(button), findsWidgets);
    });
  }
}
