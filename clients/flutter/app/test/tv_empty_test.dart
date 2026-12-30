// SPDX-License-Identifier: MPL-2.0
//
// Empty pages on a TV (DSN-074, docs/design/tv-mode.md 10.13): one large
// phrase, one explanation, one thing to do, reached with one «Down»; whole
// at every size of the interface.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart' show SourceType;
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/empty_art.dart';
import 'package:kinolune/widgets/moon.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  const screen = Rect.fromLTWH(0, 0, 1920, 1080);

  Future<AppServices> open(
    WidgetTester t,
    String lang,
    double size,
    Section at, {
    SourceDiscovery discovery = const NoSourceDiscovery(),
  }) async {
    setSurface(t, const Size(1920, 1080));
    final s = await demoServices(
      empty: true,
      discovery: discovery,
      preferences: MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true',
    );
    await s.setLocale(Locale(lang));
    await s.tvMode.load();
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(testApp(s, section: at));
    s.tvMode.set(true);
    await settle(t, 24);
    return s;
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

      testWidgets('what is on the network is there already, $lang at '
          '$percent %', (t) async {
        await open(t, lang, size, Section.home, discovery: _found);
        expect(t.takeException(), isNull);
        await capture(t, 'dsn-074-empty-found-$lang-$percent');
        final lines = size > 1.2 ? 2 : 3;
        for (final k in [
          for (var i = 0; i < lines; i++) 'tv-found-$i',
          'home-add-source',
        ]) {
          final r = t.getRect(find.byKey(ValueKey(k)));
          expect(screen.contains(r.topLeft), isTrue, reason: '$k $r');
          expect(screen.contains(r.bottomRight), isTrue, reason: '$k $r');
        }
        expect(find.byKey(ValueKey('tv-found-$lines')), findsNothing);
        // One «Down» from the bar is the first of them.
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 4);
        final at = FocusManager.instance.primaryFocus!.context!;
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('tv-found-0')),
            matching: find.byWidget(at.widget),
          ),
          findsOneWidget,
        );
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

  testWidgets('«OK» on a found one connects it', (t) async {
    final s = await open(t, 'ru', 1, Section.home, discovery: _found);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 4);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 14);
    // A media server of the network asks nothing.
    expect(s.sources.map((s) => s.name), ['Living-room NAS']);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

const _found = StaticSourceDiscovery([
  DiscoveredSource(
    type: SourceType.dlna,
    name: 'Living-room NAS',
    host: '192.0.2.10',
    url: 'http://192.0.2.10:8200/rootDesc.xml',
  ),
  DiscoveredSource(type: SourceType.smb, name: 'Attic', host: '192.0.2.11'),
  DiscoveredSource(
    type: SourceType.webdav,
    name: 'Cloud of the house with a long name for a test',
    host: '192.0.2.12',
  ),
  DiscoveredSource(type: SourceType.smb, name: 'Fourth', host: '192.0.2.13'),
]);
