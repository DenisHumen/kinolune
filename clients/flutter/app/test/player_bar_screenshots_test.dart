// SPDX-License-Identifier: MPL-2.0
// DSN-047: the player bar on every kind of screen: nothing overflows, play
// stands in the middle, on a TV at the start of its panel. With KINOLUNE_SCREENSHOTS_DIR the frames are saved.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _cases = <(String, Size, bool)>[
  ('desktop', Size(1280, 760), false),
  ('phone', Size(393, 852), false),
  ('phone_small', Size(360, 740), false),
  ('phone_landscape', Size(852, 393), false),
  ('tablet', Size(820, 1180), false),
  ('tv', Size(1920, 1080), true),
];

void main() {
  setUpAll(loadAppFonts);
  for (final (name, size, tv) in _cases) {
    testWidgets('player bar: $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 54, seconds: 8),
      );
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildKinoluneTheme(tv ? FormFactor.tv : FormFactor.desktop),
            locale: const Locale('ru'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: kLocalizationsDelegates,
            home: PlayerScreen(
              request: const PlayRequest(
                uri: '/tv/e1.mkv',
                title: 'С1 · Э10  Эпизод 10',
                chapters: [
                  PlaybackChapter(start: Duration.zero, title: 'Начало'),
                  PlaybackChapter(start: Duration(minutes: 12), title: 'Гонка'),
                  PlaybackChapter(start: Duration(minutes: 47), title: 'Финал'),
                ],
              ),
              onProgress: (_, _) {},
              engineFactory: ({bool video = true}) => engine,
              tvLayout: tv,
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));
      await engine.seek(const Duration(minutes: 46, seconds: 29));
      await t.pump(const Duration(milliseconds: 300));
      expect(t.takeException(), isNull);
      final play = t.getRect(find.byKey(const ValueKey('osd-play')));
      if (tv) {
        // DSN-068: the ring opens the low panel, inside the safe area.
        final panel = t.getRect(find.byKey(const ValueKey('tv-panel')));
        expect(play.left, greaterThan(panel.left));
        expect(play.right, lessThan(size.width / 4));
        expect(panel.left, greaterThanOrEqualTo(size.width * .05));
        expect(panel.right, lessThanOrEqualTo(size.width * .95));
        expect(panel.bottom, lessThanOrEqualTo(size.height * .97));
      } else {
        expect(play.center.dx, closeTo(size.width / 2, 1));
      }
      await capture(t, 'player_bar_$name');
      await t.tap(find.byKey(const ValueKey('osd-settings')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await capture(t, 'player_settings_$name');
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('DSN-068: the sheet of a TV takes less than a third', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildKinoluneTheme(FormFactor.tv),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: PlayerScreen(
          request: const PlayRequest(uri: '/tv/e1.mkv', title: 'Эпизод 10'),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) =>
              FakePlayerEngine(loadedDuration: const Duration(minutes: 54)),
          tvLayout: true,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.byKey(const ValueKey('osd-subtitles')));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final sheet = t.getRect(find.byKey(const ValueKey('osd-panel')));
    // With the space under it (60 of 1080): from 700 or lower, less a line.
    expect(sheet.height - 30, lessThanOrEqualTo(540 / 3));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('DSN-068: «Skip» of a TV looks like the focus', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: screenshotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildKinoluneTheme(FormFactor.tv),
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          home: PlayerScreen(
            request: const PlayRequest(
              uri: '/tv/e1.mkv',
              title: 'Эпизод 10',
              skipSegments: [
                SkipSegment(
                  kind: SkipKind.intro,
                  start: Duration.zero,
                  end: Duration(minutes: 2),
                ),
              ],
            ),
            onProgress: (_, _) {},
            engineFactory: ({bool video = true}) =>
                FakePlayerEngine(loadedDuration: const Duration(minutes: 54)),
            tvLayout: true,
          ),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    await capture(t, 'player_skip_panel_tv');
    await t.pump(const Duration(seconds: 4));
    await t.pump(const Duration(seconds: 1));
    final offer = t.getRect(find.byKey(const ValueKey('osd-skip-segment')));
    expect(offer.right, lessThanOrEqualTo(960 * .96));
    expect(offer.bottom, lessThanOrEqualTo(540 * .96));
    await capture(t, 'player_skip_tv');
    await t.pumpWidget(const SizedBox());
  });
}
