// SPDX-License-Identifier: MPL-2.0
//
// SUB-002 (ADR-0136 §2): before the subscription launches (M13) the app has
// no paid label or button anywhere — not in Settings, not in About — and
// the "Kinolune+" name is used only by the one badge widget.
//   flutter test test/kinolune_plus_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/screens/about_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _badge = find.byKey(const ValueKey('kinolune-plus-badge'));
final _account = find.byKey(const ValueKey('kinolune-plus-account'));

Widget _host(Widget child) => MaterialApp(
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: kLocalizationsDelegates,
  home: Scaffold(body: child),
);

void _expectNothingPaid() {
  expect(find.text(kPlusName), findsNothing);
  expect(find.textContaining('Kinolune+'), findsNothing);
  expect(_badge, findsNothing);
  expect(_account, findsNothing);
}

void main() {
  tearDown(() => debugKinolunePlusLaunched = null);

  test('Kinolune+ is not on sale in this build (no backend, SUB-035)', () {
    expect(plusAvailability.backendConfigured, isFalse);
    expect(kinolunePlusLaunched, isFalse);
    expect(kinolunePlusActive, isFalse);
  });

  testWidgets('before the launch the badge and the account place are empty', (
    t,
  ) async {
    await t.pumpWidget(
      _host(
        const Column(
          children: [
            KinolunePlusBadge(),
            KinolunePlusBadge(entitled: true),
            KinolunePlusAccountSlot(),
          ],
        ),
      ),
    );
    _expectNothingPaid();
  });

  testWidgets('after the launch the badge shows only when not entitled', (
    t,
  ) async {
    debugKinolunePlusLaunched = true;
    await t.pumpWidget(_host(const KinolunePlusBadge()));
    expect(_badge, findsOneWidget);
    expect(find.text(kPlusName), findsOneWidget);

    await t.pumpWidget(_host(const KinolunePlusBadge(entitled: true)));
    expect(_badge, findsNothing);

    await t.pumpWidget(_host(const KinolunePlusAccountSlot()));
    expect(_account, findsOneWidget);
  });

  testWidgets('Settings and About show no paid label or button', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await s.setShowAdvancedSettings(true);
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(KinolunePlusAccountSlot), findsOneWidget);
    _expectNothingPaid();

    Navigator.of(t.element(find.byType(SettingsScreen)))
        .push(MaterialPageRoute<void>(builder: (_) => const AboutScreen()));
    await settle(t, 8);
    expect(find.byType(AboutScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AboutScreen),
        matching: find.byType(KinolunePlusAccountSlot),
      ),
      findsOneWidget,
    );
    _expectNothingPaid();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('only the badge widget spells the subscription name', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll(r'\', '/');
      if (path.endsWith('lib/branding.dart')) continue;
      if (path.contains('/l10n/')) continue;
      // Comments may name the subscription; code may not.
      final code = f
          .readAsLinesSync()
          .where((line) => !line.trimLeft().startsWith('//'))
          .join('\n');
      if (code.contains('Kinolune+') || code.contains('kPlusName')) {
        if (!path.endsWith('lib/widgets/kinolune_plus.dart')) {
          offenders.add(path);
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
