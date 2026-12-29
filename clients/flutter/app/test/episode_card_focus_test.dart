// SPDX-License-Identifier: MPL-2.0
//
// BUG-205: the row of episodes on a TV (1920×1080) with the focus elsewhere,
// on an episode and after a long focus, in every language of the app. Only
// the still lifts, the rim stands off it, the captions do not move.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/episode_row.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 22, 12);

const _titles = {
  'en': ('Harbor Lights', 'The keeper', 'The lamp goes out on a calm night.'),
  'ru': ('Огни гавани', 'Смотритель', 'Тихой ночью на маяке гаснет лампа.'),
  'uk': ('Вогні гавані', 'Доглядач', 'Тихої ночі на маяку гасне лампа.'),
};

Future<AppServices> _services(String lang) async {
  final (show, title, overview) = _titles[lang]!;
  Progress progress(int e, {required bool watched}) => Progress(
    itemId: 'e-$e',
    positionMs: (watched ? 25 : 10) * 60000,
    durationMs: 25 * 60000,
    updatedAt: _now.subtract(Duration(hours: 10 - e)),
    watched: watched,
  );
  final s = AppServices(
    library: FakeLibrary.items(
      [
        LibraryItem(
          id: 's-1',
          kind: ItemKind.show,
          title: show,
          year: 2001,
          filePath: '/media/Shows/Harbor',
          addedAt: _now,
        ),
        for (var e = 1; e <= 6; e++)
          LibraryItem(
            id: 'e-$e',
            kind: ItemKind.episode,
            title: '$title $e',
            overview: overview,
            showId: 's-1',
            season: 1,
            episode: e,
            filePath: '/media/Shows/Harbor/S01E0$e.mkv',
            durationMs: 25 * 60000,
            addedAt: _now,
          ),
      ],
      progress: [progress(1, watched: true), progress(2, watched: false)],
    ),
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
  );
  await s.init();
  await s.setLocale(Locale(lang));
  return s;
}

void main() {
  setUpAll(loadAppFonts);

  for (final lang in _titles.keys) {
    testWidgets('golden: the episode row on a TV, $lang', (t) async {
      setSurface(t, const Size(960, 540), dpr: 2);
      await t.pumpWidget(
        testApp(
          await _services(lang),
          formFactor: FormFactor.tv,
          section: Section.shows,
        ),
      );
      await settle(t, 10);
      await t.tap(find.text(_titles[lang]!.$1).first);
      await settle(t, 10);
      await showClear(t, find.byKey(episodeRowKey, skipOffstage: false));
      await settle(t, 6);
      Future<void> golden(String state) => expectLater(
        find.byKey(screenshotKey),
        matchesGoldenFile('goldens/episode_row_tv_${state}_$lang.png'),
      );
      await golden('plain');

      Focus.of(
        t.element(
          find
              .descendant(
                of: find.byKey(showEpisodeKey('e-2')),
                matching: find.byType(AnimatedScale),
              )
              .first,
        ),
      ).requestFocus();
      await settle(t, 6);
      await golden('focus');

      await t.pump(const Duration(seconds: 4));
      await settle(t, 6);
      // DSN-067: the story is on the card itself, no window opens beside it.
      expect(find.byKey(const ValueKey('card-preview')), findsNothing);
      expect(
        t
            .widgetList<AnimatedOpacity>(
              find.byKey(const ValueKey('tv-first-about')),
            )
            .where((o) => o.opacity == 1),
        hasLength(1),
      );
      // «Up next» does not shine through the words.
      expect(
        find.byWidgetPredicate((w) => '${w.runtimeType}' == '_NextChip'),
        findsNothing,
      );
      await golden('preview');

      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
