// SPDX-License-Identifier: MPL-2.0
//
// Golden images of the key screens that had none (CI-009): films, settings,
// the player's controls and Now Playing on the four densities. Home, titles,
// music and Twitch have their own (docs/dev/testing.md §5). Like
// test/home_golden_test.dart they use the default test font. The images are
// drawn on Linux only: tools/qa/goldens.sh, or the artifact of a failed run.
//   flutter test --update-goldens test/key_screens_golden_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _densities = <(String, FormFactor, Size)>[
  ('phone', FormFactor.phone, Size(390, 844)),
  ('tablet', FormFactor.phone, Size(820, 1180)),
  ('desktop', FormFactor.desktop, Size(1280, 800)),
  ('tv', FormFactor.tv, Size(960, 540)),
];

Future<void> _golden(WidgetTester t, String name) async {
  await loadImages(t);
  expect(t.takeException(), isNull);
  await expectLater(
    find.byKey(screenshotKey),
    matchesGoldenFile('goldens/$name.png'),
  );
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  // No picture of an earlier test: the images do not depend on the order.
  setUp(resetImageCache);
  for (final (name, ff, size) in _densities) {
    for (final section in [Section.movies, Section.settings]) {
      testWidgets('${section.name} on $name', (t) async {
        setSurface(t, size);
        final services = await demoServices();
        await t.pumpWidget(testApp(services, formFactor: ff, section: section));
        await settle(t, 20);
        await _golden(t, 'key_${section.name}_$name');
      });
    }

    testWidgets('now playing on $name', (t) async {
      setSurface(t, size);
      final s = await demoServices();
      final tracks = await libraryMusic(s.library).musicTracks().first;
      await s.music.play([
        for (final x in tracks.where((x) => x.item.album == 'Nocturne Avenue'))
          musicRequest(x),
      ]);
      s.music.pause();
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t);
      // The desktop bar opens it by the title, the others anywhere.
      final title = find.byKey(const ValueKey('bar-title'));
      await t.tap(
        // DSN-064: on a TV it is the cover in the top bar.
        ff == FormFactor.tv
            ? find.byKey(const ValueKey('nav-tv-playing'))
            : title.evaluate().isEmpty
            ? find.byKey(const ValueKey('now-playing-bar'))
            : title,
      );
      await settle(t, 20);
      expect(find.byType(NowPlayingScreen), findsOneWidget);
      await _golden(t, 'key_now_playing_$name');
    });

    testWidgets('player on $name', (t) async {
      setSurface(t, size);
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 54, seconds: 8),
      );
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildKinoluneTheme(ff),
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
              tvLayout: ff == FormFactor.tv,
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));
      await engine.seek(const Duration(minutes: 46, seconds: 29));
      await t.pump(const Duration(milliseconds: 300));
      await _golden(t, 'key_player_$name');
    });
  }
}
