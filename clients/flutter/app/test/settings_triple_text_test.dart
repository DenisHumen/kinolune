// SPDX-License-Identifier: MPL-2.0
//
// BUG-423: with the text three times as large (the largest an iPhone has)
// every row of the settings fits a phone, the rare ones included. A row that
// sticks out paints a RenderFlex overflow, which fails the test.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _groups = [
  'library',
  'playback',
  'interface',
  'profile',
  'devices',
  'twitch',
  'about',
];

void main() {
  setUpAll(loadAppFonts);

  for (final code in const ['en', 'ru', 'uk']) {
    testWidgets('phone, $code, text ×3: every row of the settings fits', (
      t,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final wrong = <String>[];
      var where = '';
      final before = FlutterError.onError;
      FlutterError.onError = (d) =>
          wrong.add('$where: ${d.exceptionAsString().split('\n').first}');
      try {
        final s = await demoServices(
          preferences: MemoryPreferences(),
          advancedSettings: true,
          twitch: FakeTwitchBackend.demo(now: demoNow, signedIn: true),
        );
        await s.setLocale(Locale(code));
        setSurface(t, const Size(390, 844), dpr: 2);
        t.platformDispatcher.textScaleFactorTestValue = 3;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        for (final group in _groups) {
          where = group;
          await t.pumpWidget(
            testApp(s, formFactor: FormFactor.phone, section: Section.settings),
          );
          await settle(t, 6);
          await openSettingsGroup(t, group);
          // «Devices» is a page of its own.
          final own = find.byKey(const ValueKey('settings-content'));
          final page = t.state<ScrollableState>(
            own.evaluate().isNotEmpty
                ? settingsContent()
                : find
                      .byWidgetPredicate(
                        (w) =>
                            w is Scrollable &&
                            w.axisDirection == AxisDirection.down,
                      )
                      .hitTestable()
                      .first,
          );
          // Lazy lists: a screen at a time, to the end.
          for (var i = 0; i < 80; i++) {
            final p = page.position;
            if (p.pixels >= p.maxScrollExtent) break;
            p.jumpTo((p.pixels + 600).clamp(0, p.maxScrollExtent));
            where = '$group at ${p.pixels.round()}';
            await settle(t, 1);
          }
          expect(
            page.position.pixels,
            page.position.maxScrollExtent,
            reason: '$group was not read to its end',
          );
          await t.pumpWidget(const SizedBox());
          await settle(t, 2);
        }
      } finally {
        FlutterError.onError = before;
        debugDefaultTargetPlatformOverride = null;
      }
      expect(wrong, isEmpty);
    });
  }
}
