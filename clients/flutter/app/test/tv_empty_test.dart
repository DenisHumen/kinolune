// SPDX-License-Identifier: MPL-2.0
//
// Empty pages on a TV (DSN-074, docs/design/tv-mode.md 10.13): one large
// phrase, one explanation, one thing to do, reached with one «Down»; whole
// at every size of the interface.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/empty_art.dart';
import 'package:kinolune/widgets/moon.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  const screen = Rect.fromLTWH(0, 0, 1920, 1080);

  Future<void> open(
    WidgetTester t,
    String lang,
    double size,
    Section at,
  ) async {
    setSurface(t, const Size(1920, 1080));
    final s = await demoServices(
      empty: true,
      preferences: MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true',
    );
    await s.setLocale(Locale(lang));
    await s.tvMode.load();
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(testApp(s, section: at));
    s.tvMode.set(true);
    await settle(t, 24);
  }

  for (final lang in ['ru', 'uk']) {
    for (final size in [1.0, 1.3]) {
      final percent = (size * 100).round();
      final l = lookupAppLocalizations(Locale(lang));

      testWidgets('Home without films, $lang at $percent %', (t) async {
        await open(t, lang, size, Section.home);
        expect(t.takeException(), isNull);
        await capture(t, 'dsn-074-empty-home-$lang-$percent');
        final words = t.getRect(find.text(l.tvEmptyTitle));
        final moon = t.getRect(find.byType(MoonLamp));
        final add = t.getRect(find.byKey(const ValueKey('home-add-source')));
        expect(words.right, lessThanOrEqualTo(moon.left + 1));
        expect(words.left, closeTo(80 * size, 2));
        expect(add.left, closeTo(80 * size, 2));
        for (final r in [words, moon, add]) {
          expect(screen.contains(r.topLeft), isTrue, reason: '$r');
          expect(screen.contains(r.bottomRight), isTrue, reason: '$r');
        }
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });

      testWidgets('a section without films, $lang at $percent %', (t) async {
        await open(t, lang, size, Section.movies);
        expect(t.takeException(), isNull);
        await capture(t, 'dsn-074-empty-movies-$lang-$percent');
        expect(find.byType(EmptyState), findsOneWidget);
        expect(find.byType(EmptyArtImage), findsNothing);
        // Nothing to sort.
        expect(find.byKey(const ValueKey('tv-library-choice')), findsNothing);
        final button = find.byKey(const ValueKey('library-add-source'));
        final r = t.getRect(button);
        expect(screen.contains(r.topLeft), isTrue, reason: '$r');
        expect(screen.contains(r.bottomRight), isTrue, reason: '$r');
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 4);
        final at = FocusManager.instance.primaryFocus!.context!;
        expect(
          find.descendant(of: button, matching: find.byWidget(at.widget)),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
