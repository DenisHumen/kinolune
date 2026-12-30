// SPDX-License-Identifier: MPL-2.0
//
// UI-037: the watched state in the real screens, in Russian with real fonts:
// Home's Continue row, a show's episodes (watched, started and next, not
// watched; then Hide Spoilers) and the poster grids of shows and movies with
// the «?» of the review inbox. With KINOLUNE_SCREENSHOTS_DIR set the frames
// are written to docs/screenshots/progress/ui-037:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-037 \
//     flutter test test/watched_art_screenshots_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_review_inbox.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/episode_row.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart' show ProgressStill;
import 'package:kinolune/widgets/watched_art.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _show = 'show-moonlit-bureau';

/// Season 1 and S2E1–E3 of Moonlit Bureau watched; the demo has S2E4
/// started at 67 %.
Future<void> _watchSome(FakeLibrary lib) async {
  final eps = await lib.episodes(_show).first;
  final watched = eps.where(
    (e) => e.season == 1 || (e.season == 2 && (e.episode ?? 0) < 4),
  );
  var hours = 200;
  for (final e in watched) {
    await lib.saveProgress(
      Progress(
        itemId: e.id,
        positionMs: e.durationMs!,
        durationMs: e.durationMs!,
        updatedAt: demoNow.subtract(Duration(hours: hours--)),
        watched: true,
      ),
    );
  }
}

void main() {
  setUpAll(loadAppFonts);

  for (final (name, ff, size) in <(String, FormFactor, Size)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('tv', FormFactor.tv, const Size(960, 540)),
  ]) {
    testWidgets('screens on $name', (t) async {
      setSurface(t, size, dpr: name == 'tv' ? 2 : 1);
      final lib = FakeLibrary.demo(scanStepDelay: Duration.zero);
      await _watchSome(lib);
      final movies = await lib.movies().first;
      final unsure = movies.firstWhere(
        (m) => m.title == 'Paper Lanterns', // l10n-ignore
        orElse: () => movies.last,
      );
      final services = await demoServices(
        library: lib,
        reviewInbox: FakeReviewInbox(
          entries: [
            ReviewEntry(
              workId: 1,
              itemId: unsure.id,
              state: ReviewState.check,
              title: unsure.title,
              confidence: .62,
            ),
          ],
        ),
      );
      services.locale.value = const Locale('ru');

      // Home: the Continue row shows whole stills with a bar (DSN-033).
      await t.pumpWidget(testApp(services, formFactor: ff));
      await settle(t);
      expect(find.byKey(watchedBlurKey), findsNothing);
      // DSN-065: a TV has its own first row.
      expect(
        ff == FormFactor.tv
            ? find.byKey(const ValueKey('tv-home-first'))
            : find.byType(ProgressStill),
        findsWidgets,
      );
      await capture(t, '01-home-continue-$name');

      // Shows: unwatched episode counts.
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      await t.pumpWidget(
        testApp(services, formFactor: ff, section: Section.shows),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('badge-left-$_show')), findsOneWidget);
      await capture(t, '02-shows-grid-$name');

      // A show: watched, started and next, not watched.
      await t.tap(find.text('Moonlit Bureau').first);
      await settle(t);
      expect(find.byType(ShowDetailScreen), findsOneWidget);
      final card = find.byKey(showEpisodeKey('$_show-s2e4'));
      // UI-055: the episode row in the lower part of the frame, the hero
      // above; it opens on S2E4, the next episode.
      await Scrollable.ensureVisible(
        t.element(find.byKey(episodeRowKey, skipOffstage: false)),
        alignment: .7,
      );
      await settle(t, 4);
      expect(card, findsOneWidget);
      // DSN-045: a started episode keeps its whole still; the bar tells how
      // far it is.
      expect(
        find.descendant(of: card, matching: find.byKey(watchedBlurKey)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: card,
          // The label only: a frame means focus (BUG-205, DSN-053).
          matching: find.text(t.element(card).l10n.watchedNext),
        ),
        findsOneWidget,
      );
      await capture(t, '03-show-episodes-$name');

      // Hide Spoilers: future episodes blurred whole, with their number.
      await services.setHideSpoilers(true);
      await settle(t, 4);
      expect(
        find.descendant(
          of: find.byKey(showEpisodeKey('$_show-s2e5')),
          matching: find.byKey(watchedHiddenKey),
        ),
        findsOneWidget,
      );
      await capture(t, '04-show-spoilers-$name');
      await services.setHideSpoilers(false);

      // Movies: bars, marks and «?».
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      await t.pumpWidget(
        testApp(services, formFactor: ff, section: Section.movies),
      );
      await settle(t);
      expect(find.byKey(ValueKey('badge-review-${unsure.id}')), findsOneWidget);
      await capture(t, '05-movies-grid-$name');

      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
