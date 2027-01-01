// SPDX-License-Identifier: MPL-2.0
//
// META-031 / META-042: «Распознавать аниме по кадрам» in Settings — on by
// default since META-042, remembered, handed to the library only once the
// user was told (the one-time home notice, ADR-0105); a stored consent of
// before META-042 keeps working without the notice; «Выключить» stops every
// upload; the «почему» line of a candidate the frames named; and «Распознано
// по кадрам (trace.moe)» on the page of a title the frames recognised.
// With KINOLUNE_SCREENSHOTS_DIR set the frames are written (in Russian):
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/meta-042 \
//     flutter test test/anime_frame_search_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/review/review_inbox_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));
final en = lookupAppLocalizations(const Locale('en'));
final uk = lookupAppLocalizations(const Locale('uk'));

final _movie = LibraryItem(
  id: 'm-anime',
  kind: ItemKind.movie,
  title: 'Hoshi no Haitatsunin',
  year: 2021,
  filePath: '/media/Anime/Hoshi no Haitatsunin.mkv',
  durationMs: 90 * 60000,
  addedAt: DateTime(2026, 12, 1),
);

/// A library with frames to send (what the core's `frames_to_send` says)
/// and a movie the frames recognised.
class _FrameLib extends FakeLibrary implements LibraryAnimeDb {
  _FrameLib({this.pending = 2})
    : super.items(
        [_movie],
        details: {_movie.id: const ItemDetails(recognizedByFrames: true)},
      );

  int pending;

  @override
  String? animeDbBundledPath;
  @override
  bool animeDataUpdates = false;
  @override
  bool animeFrameSearch = false;

  @override
  Future<int> framesToSend() async => pending;

  @override
  Future<AnimeDbStatus?> animeDbStatus() async => null;

  @override
  Future<AnimeDbRefresh> refreshAnimeDb({bool force = false}) async =>
      AnimeDbRefresh.upToDate;
}

Future<AppServices> _services(_FrameLib lib, {Preferences? prefs}) async {
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
  );
  await s.init();
  s.locale.value = const Locale('ru');
  return s;
}

/// With the clock of the computer: an app built with the anime database
/// copies it to the disk first, and the clock of a test never gets there.
Future<AppServices> _started(
  WidgetTester t,
  _FrameLib lib, {
  Preferences? prefs,
}) async => (await t.runAsync(() => _services(lib, prefs: prefs)))!;

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await initializeDateFormatting();
  });

  test('the «почему» line of a frame candidate', () {
    const s = MatchSignals(provider: 'trace_moe', title: 0.9, tier: 'frames');
    expect(reviewWhy(ru, s), 'Почему: совпало 90 % кадров (trace.moe)');
    expect(reviewWhy(en, s), contains('90% of the frames match'));
  });

  test('the card label in every language', () {
    expect(ru.detailRecognizedByFrames, 'Распознано по кадрам (trace.moe)');
    expect(en.detailRecognizedByFrames, 'Recognised by its frames (trace.moe)');
    expect(uk.detailRecognizedByFrames, 'Розпізнано за кадрами (trace.moe)');
  });

  group('default on, nothing sent before the notice', () {
    test('a fresh install: on, but the library waits for the notice', () async {
      final lib = _FrameLib();
      final s = await _services(lib);
      expect(s.animeFrameSearch.value, isTrue);
      expect(s.frameSearchNoticeSeen.value, isFalse);
      expect(lib.animeFrameSearch, isFalse);
      expect(await s.framesAwaitingNotice(), 2);

      await s.acknowledgeFrameSearchNotice();
      expect(lib.animeFrameSearch, isTrue);
      expect(await s.framesAwaitingNotice(), 0);
      expect(
        await s.preferences.read(Preferences.animeFrameSearchNotice),
        'seen',
      );
      // The switch itself was never touched: it stays the default.
      expect(await s.preferences.read(Preferences.animeFrameSearch), isNull);
    });

    test('nothing to send: no notice', () async {
      final s = await _services(_FrameLib(pending: 0));
      expect(await s.framesAwaitingNotice(), 0);
    });

    test('an explicit consent of before META-042 needs no notice', () async {
      final prefs = MemoryPreferences()
        ..values[Preferences.animeFrameSearch] = 'true';
      final lib = _FrameLib();
      final s = await _services(lib, prefs: prefs);
      expect(s.frameSearchNoticeSeen.value, isTrue);
      expect(lib.animeFrameSearch, isTrue);
      expect(await s.framesAwaitingNotice(), 0);
    });

    test('turned off: stays off, no notice, nothing sent', () async {
      final prefs = MemoryPreferences()
        ..values[Preferences.animeFrameSearch] = 'false';
      final lib = _FrameLib();
      final s = await _services(lib, prefs: prefs);
      expect(s.animeFrameSearch.value, isFalse);
      expect(lib.animeFrameSearch, isFalse);
      expect(await s.framesAwaitingNotice(), 0);
    });
  });

  for (final (name, ff, size) in <(String, FormFactor, Size)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('phone', FormFactor.phone, const Size(390, 844)),
  ]) {
    testWidgets('the home notice: «Понятно» lets frames go ($name)', (t) async {
      setSurface(t, size, dpr: name == 'phone' ? 2 : 1);
      final lib = _FrameLib();
      final s = await _started(t, lib);
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.home));
      await settle(t, 8);
      final card = find.byKey(const ValueKey('home-frame-search-notice'));
      expect(card, findsOneWidget);
      expect(find.text(ru.frameSearchNoticeTitle), findsOneWidget);
      // BUG-220: one line first, the rest behind the button.
      expect(find.text(ru.frameSearchNoticeShort), findsOneWidget);
      expect(find.text(ru.frameSearchNoticeBody), findsNothing);
      await capture(t, '0${name == 'desktop' ? 1 : 2}-notice-$name');
      final more = find.byKey(const ValueKey('frame-search-notice-more'));
      await Scrollable.ensureVisible(t.element(more), alignment: 0.5);
      await settle(t, 2);
      await t.tap(more);
      await settle(t, 2);
      expect(find.text(ru.frameSearchNoticeBody), findsOneWidget);
      expect(find.text(ru.frameSearchNoticeWhere), findsOneWidget);

      final ok = find.byKey(const ValueKey('frame-search-notice-ok'));
      // Clear of the floating tab bar of a phone.
      Scrollable.ensureVisible(t.element(ok), alignment: 0.5);
      await settle(t, 4);
      await t.tap(ok);
      await settle(t, 4);
      expect(card, findsNothing);
      expect(lib.animeFrameSearch, isTrue);
      expect(s.animeFrameSearch.value, isTrue);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('the home notice: «Выключить» turns it off', (t) async {
    setSurface(t, const Size(1280, 800));
    final lib = _FrameLib();
    final s = await _started(t, lib);
    await t.pumpWidget(testApp(s, section: Section.home));
    await settle(t, 8);
    final off = find.byKey(const ValueKey('frame-search-notice-off'));
    // Clear of the floating tab bar of a phone.
    Scrollable.ensureVisible(t.element(off), alignment: 0.5);
    await settle(t, 4);
    await t.tap(off);
    await settle(t, 4);
    expect(
      find.byKey(const ValueKey('home-frame-search-notice')),
      findsNothing,
    );
    expect(s.animeFrameSearch.value, isFalse);
    expect(lib.animeFrameSearch, isFalse);
    expect(await s.preferences.read(Preferences.animeFrameSearch), 'false');
    expect(await s.framesAwaitingNotice(), 0);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the page of a title the frames recognised says so', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await _started(t, _FrameLib(pending: 0));
    await t.pumpWidget(testApp(s, section: Section.movies));
    await settle(t, 8);
    final context = t.element(find.byType(AppShell));
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => MovieDetailScreen(item: _movie)),
    );
    await settle(t, 12);
    expect(
      find.byKey(const ValueKey('detail-recognized-by-frames')),
      findsOneWidget,
    );
    expect(find.text(ru.detailRecognizedByFrames), findsOneWidget);
    await capture(t, '03-detail-desktop');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final (name, ff, size) in <(String, FormFactor, Size)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('phone', FormFactor.phone, const Size(390, 844)),
  ]) {
    testWidgets('the switch is on by default and remembered ($name)', (
      t,
    ) async {
      setSurface(t, size, dpr: name == 'phone' ? 2 : 1);
      final services = await demoServices(advancedSettings: true);
      expect(services.animeFrameSearch.value, isTrue);
      expect(
        await services.preferences.read(Preferences.animeFrameSearch),
        isNull,
      );
      services.locale.value = const Locale('ru');
      await t.pumpWidget(
        testApp(services, formFactor: ff, section: Section.settings),
      );
      await settle(t);
      final tile = find.byKey(const ValueKey('settings-anime-frame-search'));
      // DSN-029: in the «library» group of Settings.
      await openSettingsGroup(t, 'library');
      await t.ensureVisible(tile);
      await settle(t, 2);
      Scrollable.ensureVisible(
        t.element(tile),
        alignment: name == 'phone' ? 0.5 : 0.6,
      );
      await settle(t, 4);
      expect(find.text(ru.settingsAnimeFrameSearch), findsOneWidget);
      expect(find.text(ru.settingsAnimeFrameSearchSubtitle), findsOneWidget);

      await t.tap(tile);
      await settle(t, 2);
      expect(services.animeFrameSearch.value, isFalse);
      expect(
        await services.preferences.read(Preferences.animeFrameSearch),
        'false',
      );
      // Changing the switch is having read what it does.
      expect(services.frameSearchNoticeSeen.value, isTrue);

      await t.tap(tile);
      await settle(t, 2);
      expect(services.animeFrameSearch.value, isTrue);
      expect(
        await services.preferences.read(Preferences.animeFrameSearch),
        'true',
      );
      await capture(t, '0${name == 'desktop' ? 4 : 5}-settings-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
