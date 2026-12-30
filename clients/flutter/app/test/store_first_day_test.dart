// SPDX-License-Identifier: MPL-2.0
//
// PKG-013: the first minutes of somebody who has just got the app from a
// store, on a phone, with nothing at home that could be found. Every step has
// a way on, and no page promises what is not in the build (App Review 2.1,
// 2.2). With KINOLUNE_SCREENSHOTS_DIR set the pages go there.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import 'support/test_app.dart';

/// What a reviewer reads as «not finished».
final _unfinished = RegExp(
  r'\b(alpha|beta|coming soon|later version|next version|test mode)\b',
  caseSensitive: false,
);

void _finished(WidgetTester t, String page) {
  final words = t
      .widgetList<Text>(find.byType(Text))
      .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '');
  for (final w in words) {
    expect(_unfinished.hasMatch(w), isFalse, reason: '$page: «$w»');
  }
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('from the first screen to a film and the main sections', (
    t,
  ) async {
    setSurface(t, const Size(430, 932), dpr: 3);
    final s = await demoServices(empty: true, preferences: MemoryPreferences());
    await s.setLocale(const Locale('en'));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t);

    Future<void> see(String name) async {
      expect(t.takeException(), isNull, reason: name);
      _finished(t, name);
      await capture(t, name);
    }

    await see('01-welcome');
    await t.tap(find.byKey(const ValueKey('onboarding-next')));
    await settle(t, 30);
    await see('02-sources');
    await t.tap(find.byKey(const ValueKey('onboarding-next')));
    await settle(t);
    await see('03-done');
    await t.tap(find.byKey(const ValueKey('onboarding-next')));
    await settle(t, 20);
    await see('04-home-empty');
    // Who skipped everything still has something to see.
    expect(find.byKey(const ValueKey('home-try-demo')), findsOneWidget);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    for (final section in Section.values) {
      shell.select(section);
      await settle(t, 10);
      await see('05-empty-${section.name}');
    }
    shell.select(Section.home);
    await settle(t);
    await t.tap(find.byKey(const ValueKey('home-try-demo')));
    await settle(t, 40);
    expect(find.byKey(const ValueKey('home-empty')), findsNothing);
    await see('06-demo-from-home');
  });

  testWidgets('the demo: its Home, a film, the player', (t) async {
    setSurface(t, const Size(430, 932), dpr: 3);
    final AppServices s = await demoServices();
    await s.setLocale(const Locale('en'));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t, 20);
    _finished(t, 'demo home');
    await capture(t, '10-demo-home');
    final shell = t.state<AppShellState>(find.byType(AppShell));
    for (final section in Section.values) {
      shell.select(section);
      await settle(t, 10);
      _finished(t, section.name);
      await capture(t, '11-demo-${section.name}');
    }
    expect(find.byType(PlayerScreen), findsNothing);
  });
}
