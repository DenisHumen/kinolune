// SPDX-License-Identifier: MPL-2.0
//
// META-016: the review inbox «На проверку» — the row with a badge in
// Settings → Медиатека, the list, a work's candidates with the «почему»
// line, «Верно», another candidate, manual search, «Это не фильм», and
// «Исправить распознавание» opening the same page. With
// KINOLUNE_SCREENSHOTS_DIR set the frames are written (in Russian):
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/meta-016 \
//     flutter test test/review_inbox_test.dart

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_review_inbox.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/review/review_inbox_screen.dart';
import 'package:kinolune/screens/fix_match_dialog.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tapKey(WidgetTester t, String key) async {
  final f = _key(key);
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await settle(t, 6);
}

Future<(AppServices, FakeReviewInbox)> _open(
  WidgetTester t, {
  FakeReviewInbox? inbox,
  Locale locale = const Locale('ru'),
  Size size = const Size(1280, 900),
}) async {
  setSurface(t, size);
  final review = inbox ?? FakeReviewInbox.demo();
  final s = await demoServices(reviewInbox: review);
  s.locale.value = locale;
  await t.pumpWidget(testApp(s, section: Section.settings));
  await settle(t);
  return (s, review);
}

Future<void> _openInbox(WidgetTester t) async {
  await _tapKey(t, 'settings-review-inbox');
  await settle(t, 4);
}

void main() {
  setUpAll(loadAppFonts);

  test('the «почему» line names the strongest signals', () {
    const s = MatchSignals(
      title: 0.85,
      fileYear: 2013,
      year: 2013,
      lostMarker: 'ova',
      episodesOk: 3,
      durationError: 0.03,
      language: true,
      tied: true,
    );
    final why = reviewWhy(ru, s);
    expect(why, startsWith('Почему: '));
    for (final part in [
      ru.reviewWhyTitle(85),
      ru.reviewWhyYearSame(2013),
      ru.reviewWhyLostMarker('OVA'),
      ru.reviewWhyEpisodesFit,
      ru.reviewWhyDurationFits,
      ru.reviewWhyLanguage,
      ru.reviewWhyTied,
    ]) {
      expect(why, contains(part));
    }
    expect(
      reviewWhy(en, const MatchSignals(fileYear: 2001, year: 2009)),
      contains(en.reviewWhyYearDiffers(2001, 2009)),
    );
    expect(
      reviewWhy(en, const MatchSignals(episodesBad: 2, episodesOk: 5)),
      contains(en.reviewWhyEpisodesMissing(2)),
    );
    expect(reviewWhy(en, const MatchSignals()), isEmpty);
  });

  testWidgets('settings row with a badge, the list and «Верно»', (t) async {
    final (_, inbox) = await _open(t);
    expect(_key('settings-review-inbox'), findsOneWidget);
    expect(
      find.descendant(of: _key('review-inbox-badge'), matching: find.text('3')),
      findsOneWidget,
    );
    expect(find.text(ru.reviewInboxSubtitle(1, 2)), findsOneWidget);
    await t.runAsync(
      () => Scrollable.ensureVisible(
        t.element(_key('settings-review-inbox')),
        alignment: 0.4,
      ),
    );
    await settle(t, 4);
    await capture(t, 'meta-016-settings-row');

    await _openInbox(t);
    expect(_key('review-entry-901'), findsOneWidget);
    expect(_key('review-entry-902'), findsOneWidget);
    expect(_key('review-entry-903'), findsOneWidget);
    // Shown results to check first.
    expect(
      t.getTopLeft(_key('review-entry-901')).dy,
      lessThan(t.getTopLeft(_key('review-entry-902')).dy),
    );
    expect(find.textContaining(ru.reviewStateCheck), findsOneWidget);
    expect(find.textContaining(ru.reviewStateManual), findsNWidgets(2));
    await capture(t, 'meta-016-inbox');

    await _tapKey(t, 'review-entry-901');
    // One question, how sure the app is in words (DSN-054).
    expect(
      find.text('${ru.reviewIsItThis} ${ru.reviewSureLikely}.'),
      findsOneWidget,
    );
    expect(find.text('Хвост феи'), findsOneWidget);
    await _tapKey(t, 'review-why-46261');
    expect(find.textContaining(ru.reviewWhyLostMarker('OVA')), findsWidgets);
    expect(_key('review-choose-60866'), findsOneWidget);
    await capture(t, 'meta-016-check');
    await _tapKey(t, 'review-confirm');
    expect(inbox.log, ['confirm:901']);
    // Back on the list, which has reloaded.
    expect(_key('review-entry-901'), findsNothing);
    expect(_key('review-entry-902'), findsOneWidget);
  });

  testWidgets('another candidate, manual search and «Это не фильм»', (t) async {
    final (_, inbox) = await _open(t);
    await _openInbox(t);

    // A weak candidate of the manual queue.
    await _tapKey(t, 'review-entry-902');
    expect(
      find.text('${ru.reviewIsItThis} ${ru.reviewSureMaybe}.'),
      findsOneWidget,
    );
    await _tapKey(t, 'review-why-212162');
    expect(find.textContaining(ru.reviewWhyYearSame(2013)), findsOneWidget);
    await capture(t, 'meta-016-manual');
    await _tapKey(t, 'review-confirm');
    expect(inbox.log, ['choose:902:212162']);

    // No candidates: search by title and year.
    await _tapKey(t, 'review-entry-903');
    expect(find.text(ru.reviewNoCandidates), findsOneWidget);
    expect(_key('review-sample-path'), findsOneWidget);
    await t.enterText(_key('review-search-title'), 'Unknown thing');
    await _tapKey(t, 'review-search');
    expect(_key('review-search-nothing'), findsOneWidget);
    await t.enterText(_key('review-search-title'), 'inception');
    await t.enterText(_key('review-search-year'), '2010');
    await _tapKey(t, 'review-search');
    expect(_key('review-found-27205'), findsOneWidget);
    // The snack bar of the choice above goes first.
    await t.pump(const Duration(seconds: 5));
    await settle(t, 4);
    await capture(t, 'meta-016-search');
    expect(inbox.log.where((e) => e.startsWith('search:903:')).length, 2);

    // Not a movie after all.
    await _tapKey(t, 'review-not-media');
    expect(inbox.log.last, 'not_media:903');
    expect(_key('review-entry-903'), findsNothing);
    expect(_key('review-entry-901'), findsOneWidget);
  });

  testWidgets('another one becomes the question, «Да» chooses it', (t) async {
    final (_, inbox) = await _open(t);
    await _openInbox(t);
    await _tapKey(t, 'review-entry-901');
    await _tapKey(t, 'review-choose-60866');
    // Not told yet: it is only what is asked about now; the shown one takes
    // its place in the row.
    expect(inbox.log, isEmpty);
    expect(_key('review-choose-46261'), findsOneWidget);
    expect(_key('review-choose-60866'), findsNothing);
    await _tapKey(t, 'review-confirm');
    expect(inbox.log, ['choose:901:60866']);
  });

  testWidgets('one by one: an answer can be taken back', (t) async {
    final (_, inbox) = await _open(t);
    await _openInbox(t);
    await _tapKey(t, 'review-run');
    expect(find.text(ru.reviewRunOf(1, 3)), findsOneWidget);
    await _tapKey(t, 'review-confirm');
    // The next question is there; the answer waits while «Отменить» does.
    expect(find.text(ru.reviewRunOf(2, 3)), findsOneWidget);
    expect(inbox.log, isEmpty);
    expect(find.text(ru.reviewRunKept('Хвост феи')), findsOneWidget);
    await _tapKey(t, 'review-undo');
    await settle(t, 6);
    expect(find.text(ru.reviewRunOf(1, 3)), findsOneWidget);
    expect(inbox.log, isEmpty);

    // The next answer sends the one before it.
    await _tapKey(t, 'review-confirm');
    await _tapKey(t, 'review-confirm');
    expect(inbox.log, ['confirm:901']);
    expect(find.text(ru.reviewRunOf(3, 3)), findsOneWidget);
    // Past the last one the list comes back: what was answered has left it,
    // and can still be taken back.
    await _tapKey(t, 'review-skip');
    await settle(t, 6);
    expect(inbox.log, ['confirm:901']);
    expect(_key('review-entry-903'), findsOneWidget);
    expect(_key('review-entry-902'), findsNothing);
    await _tapKey(t, 'review-undo');
    expect(_key('review-entry-902'), findsOneWidget);
    expect(inbox.log, ['confirm:901']);
  });

  testWidgets('one by one: the last answer has an «Отменить» too, then it is '
      'told by itself', (t) async {
    final (_, inbox) = await _open(t);
    await _openInbox(t);
    await _tapKey(t, 'review-run');
    await _tapKey(t, 'review-skip');
    await _tapKey(t, 'review-skip');
    await _tapKey(t, 'review-not-media');
    await settle(t, 6);
    expect(_key('review-entry-903'), findsNothing);
    expect(_key('review-undo'), findsOneWidget);
    expect(inbox.log, isEmpty);
    await t.pump(const Duration(seconds: 9));
    await settle(t, 4);
    expect(inbox.log, ['not_media:903']);
    expect(_key('review-undo'), findsNothing);
    expect(_key('review-entry-903'), findsNothing);
  });

  testWidgets('leaving the list tells the last answer', (t) async {
    final (_, inbox) = await _open(t);
    await _openInbox(t);
    await _tapKey(t, 'review-run');
    await _tapKey(t, 'review-confirm');
    await t.binding.handlePopRoute();
    await settle(t, 8);
    expect(inbox.log, isEmpty);
    await t.binding.handlePopRoute();
    await settle(t, 8);
    expect(inbox.log, ['confirm:901']);
  });

  group('TV, the keys of the remote alone', () {
    Future<FakeReviewInbox> open(WidgetTester t) async {
      setSurface(t, const Size(1920, 1080));
      final inbox = FakeReviewInbox.demo();
      final s = await demoServices(reviewInbox: inbox);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      unawaited(
        Navigator.of(t.element(find.byType(AppShell))).push(
          MaterialPageRoute<void>(
            builder: (_) => ReviewInboxScreen(inbox: inbox),
          ),
        ),
      );
      await settle(t, 10);
      return inbox;
    }

    String? lit() => FocusManager.instance.primaryFocus?.debugLabel;

    Future<void> run(WidgetTester t) async {
      // From the first row up to «Проверить по одному».
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 10);
      expect(find.text(ru.reviewRunOf(1, 3)), findsOneWidget);
      expect(lit(), 'review-yes');
    }

    testWidgets('every question starts at «Да»; one press up is '
        '«Отменить»', (t) async {
      final inbox = await open(t);
      await run(t);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 10);
      expect(find.text(ru.reviewRunOf(2, 3)), findsOneWidget);
      expect(lit(), 'review-yes');

      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(lit(), 'review-undo');
      // It does not go from under the remote.
      await t.pump(const Duration(seconds: 9));
      await settle(t, 4);
      expect(lit(), 'review-undo');
      expect(inbox.log, isEmpty);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 10);
      expect(find.text(ru.reviewRunOf(1, 3)), findsOneWidget);
      expect(lit(), 'review-yes');
      expect(inbox.log, isEmpty);
    });

    testWidgets('«Назад» keeps the way to take the answer back', (t) async {
      final inbox = await open(t);
      await run(t);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 10);
      await t.binding.handlePopRoute();
      await settle(t, 10);
      expect(_key('review-entry-901'), findsNothing);
      for (var i = 0; i < 4 && lit() != 'review-undo'; i++) {
        await pressKey(
          t,
          i == 0 ? LogicalKeyboardKey.arrowUp : LogicalKeyboardKey.arrowLeft,
        );
      }
      expect(lit(), 'review-undo');
      await pressKey(t, LogicalKeyboardKey.select);
      expect(_key('review-entry-901'), findsOneWidget);
      expect(inbox.log, isEmpty);
    });
  });

  testWidgets('an empty inbox says so; no row without an inbox', (t) async {
    await _open(t, inbox: FakeReviewInbox(), locale: const Locale('en'));
    expect(find.text(en.reviewInboxSubtitleEmpty), findsOneWidget);
    expect(_key('review-inbox-badge'), findsNothing);
    await _openInbox(t);
    expect(_key('review-inbox-empty'), findsOneWidget);
  });

  testWidgets('«Исправить распознавание» opens the review page', (t) async {
    setSurface(t, const Size(1280, 900));
    final s = await demoServices();
    final movie = (await s.library.movies().first).first;
    final inbox = FakeReviewInbox(
      entries: [
        ReviewEntry(
          workId: 7,
          itemId: movie.id,
          state: ReviewState.manual,
          title: movie.title,
          samplePath: movie.filePath,
        ),
      ],
    );
    final withInbox = await demoServices(reviewInbox: inbox);
    await t.pumpWidget(testApp(withInbox, section: Section.settings));
    await settle(t);
    final context = t.element(find.byType(Scaffold).first);
    unawaited(showFixMatchDialog(context, movie));
    await settle(t, 6);
    expect(_key('review-search-title'), findsOneWidget);
    expect(_key('review-not-media'), findsOneWidget);
  });

  testWidgets('BUG-440: a folder of the app is «This device»', (t) async {
    setSurface(t, const Size(390, 844));
    final movie = (await (await demoServices()).library.movies().first).first;
    final inbox = FakeReviewInbox(
      entries: [
        ReviewEntry(
          workId: 7,
          itemId: movie.id,
          state: ReviewState.manual,
          title: movie.title,
          samplePath:
              '/var/mobile/Containers/Data/Application/'
              '4291B51B-D6B4-4BD4-810A-7AB209AF4819/Documents/Shows/A (1949)',
        ),
      ],
    );
    final services = await demoServices(reviewInbox: inbox);
    await t.pumpWidget(testApp(services, section: Section.settings));
    await settle(t);
    unawaited(
      showFixMatchDialog(t.element(find.byType(Scaffold).first), movie),
    );
    await settle(t, 6);
    final shown = t.widget<Text>(_key('review-sample-path')).data!;
    expect(shown, endsWith(' / Shows / A (1949)'));
    expect(shown, isNot(contains('Containers')));
  });

  testWidgets('without an inbox the plain fix dialog stays', (t) async {
    setSurface(t, const Size(1280, 900));
    final plain = await demoServices();
    final movie = (await plain.library.movies().first).first;
    await t.pumpWidget(testApp(plain, section: Section.settings));
    await settle(t);
    final c2 = t.element(find.byType(Scaffold).first);
    unawaited(showFixMatchDialog(c2, movie));
    await settle(t, 6);
    expect(_key('fix-match'), findsOneWidget);
    expect(_key('review-search-title'), findsNothing);
  });

  group('META-036: the title and its adjustments apart', () {
    // BUG-023: an exact original title, two years off its premiere.
    const split = MatchSignals(
      title: 0.94,
      titleSimilarity: 1,
      yearAdjust: -0.08,
      kindAdjust: 0.02,
      tier: 'exact',
      matchedTitle: 'Plan 9 from Outer Space',
      fileYear: 1959,
      year: 1957,
      fileKind: 'movie',
      kind: 'movie',
    );
    // The same stored before the split: the score is all there is.
    const old = MatchSignals(
      title: 0.752,
      tier: 'exact',
      fileYear: 1959,
      year: 1957,
      fileKind: 'movie',
      kind: 'movie',
    );

    test('the reason line in every language', () {
      expect(
        reviewWhy(ru, split),
        'Почему: название совпало на 100 % · год отличается на 2 (−8 %)',
      );
      expect(
        reviewWhy(en, split),
        'Why: title matches by 100% · year differs by 2 (−8%)',
      );
      final uk = lookupAppLocalizations(const Locale('uk'));
      expect(reviewWhy(uk, split), contains(uk.reviewWhyYearOff(2, '−8')));
      // The remake penalty and another type are their own parts.
      const remake = MatchSignals(
        title: 0.752,
        titleSimilarity: 1,
        yearAdjust: -0.08,
        remakeAdjust: -0.188,
        kindAdjust: -0.02,
        fileYear: 1960,
        year: 1957,
      );
      expect(
        reviewWhy(ru, remake),
        'Почему: название совпало на 100 % · год отличается на 3 (−8 %) · '
        'возможно, ремейк (−19 %) · тип не совпал (−2 %)',
      );
      // Old rows read as before.
      expect(
        reviewWhy(ru, old),
        'Почему: название совпало на 75 % · '
        '${ru.reviewWhyYearDiffers(1959, 1957)}',
      );
      expect(reviewSignals(ru, split).map((x) => (x.text, x.good)), [
        (ru.reviewWhyTitle(100), true),
        (ru.reviewWhyYearOff(2, '−8'), false),
      ]);
    });

    test('BUG-075: a season the scan and the renumbering read differently '
        'comes first', () {
      const conflict = MatchSignals(
        title: 0.95,
        tier: 'exact',
        fileKind: 'anime',
        kind: 'tv',
        scanSeason: 2,
        nameSeason: 1,
      );
      expect(reviewSignals(ru, conflict).first, (
        text: 'сезон неясен: по раскладке файлов — 2, по имени файла — 1',
        good: false,
      ));
      expect(reviewWhy(en, conflict), contains('season unclear: 2'));
      // Without the conflict nothing is said about seasons.
      const layout = MatchSignals(
        title: 0.95,
        tier: 'exact',
        seasonCollision: '1,2',
        beyondProvider: 'S1E25',
        unplaced: true,
        specialGuessed: true,
      );
      final why = reviewSignals(ru, layout).map((x) => x.text).toList();
      expect(why, contains(ru.reviewWhySeasonCollision('1, 2')));
      expect(why, contains(ru.reviewWhyBeyondProvider('S1E25')));
      expect(why, contains(ru.reviewWhyUnplaced));
      expect(why, contains(ru.reviewWhySpecialGuessed));
      const plain = MatchSignals(title: 0.95, tier: 'exact', scanSeason: 2);
      expect(
        reviewSignals(ru, plain).map((x) => x.text),
        isNot(contains(startsWith('сезон неясен'))),
      );
    });

    testWidgets('«Почему?» says 100 %, not 75 %', (t) async {
      ReviewEntry entry(int id, MatchSignals signals) => ReviewEntry(
        workId: id,
        itemId: 'm$id',
        state: ReviewState.check,
        title: 'План 9 из открытого космоса',
        localTitle: 'Plan 9 from Outer Space',
        year: 1957,
        confidence: 0.75,
        samplePath: 'Movies/Plan 9 from Outer Space (1959).mkv',
        signals: signals,
        candidates: [
          MatchCandidate(
            extKind: 'movie',
            extId: '$id',
            title: 'План 9 из открытого космоса',
            year: 1957,
            score: 0.75,
            current: true,
            signals: signals,
          ),
        ],
      );
      await _open(
        t,
        inbox: FakeReviewInbox(entries: [entry(951, split), entry(952, old)]),
      );
      await _openInbox(t);
      await _tapKey(t, 'review-entry-951');
      await _tapKey(t, 'review-why-951');
      expect(find.text('название совпало на 100 %'), findsOneWidget);
      expect(find.text('год отличается на 2 (−8 %)'), findsOneWidget);
      await capture(t, 'meta-036-inbox');
      await _tapKey(t, 'review-back');
      await _tapKey(t, 'review-entry-952');
      await _tapKey(t, 'review-why-952');
      expect(find.text('название совпало на 75 %'), findsOneWidget);
    });
  });
}
