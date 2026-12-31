// SPDX-License-Identifier: MPL-2.0
//
// UI-063, the rest of the card menu: «Оценить ›» (1–5 stars of the
// profile, LIB-022), «Информация о файле» (the probe data in a sheet),
// «Скрыть из «Продолжить просмотр»» (Home leaves the card out until it is
// played again, «Отменить» puts it back), «Отметить сезон» and «Отметить
// все предыдущие» from an episode's menu (UI-049), and the menu of a saved
// Twitch stream (play, open on Twitch, copy link).

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/continue_hidden.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/screens/twitch/twitch_archive_screens.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/k_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show LibraryLabels;

import 'support/test_app.dart';

final _now = DateTime(2026, 11, 14, 12);

final _movie = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 1995,
  filePath: '/media/Movies/Alpha Station.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 9)),
);

final _show = LibraryItem(
  id: 's-cosmos',
  kind: ItemKind.show,
  title: 'Cosmos Bay',
  year: 2019,
  filePath: '/media/Shows/Cosmos Bay',
  addedAt: _now.subtract(const Duration(days: 30)),
);

LibraryItem _episode(int n, {int season = 1}) => LibraryItem(
  id: 'e-cosmos-$season-$n',
  kind: ItemKind.episode,
  title: 'Episode $n',
  showId: _show.id,
  season: season,
  episode: n,
  filePath: '/media/Shows/Cosmos Bay/S0${season}E0$n.mkv',
  durationMs: 40 * 60000,
  addedAt: _now.subtract(const Duration(days: 30)),
);

/// A library that keeps the profile's stars (LIB-022).
class _RatedLibrary extends FakeLibrary implements LibraryLabels {
  _RatedLibrary(super.items, {super.progress, super.details}) : super.items();

  final ratings = <String, int>{};

  @override
  Future<int?> itemRating(String itemId) async => ratings[itemId];

  @override
  Future<void> setItemRating(String itemId, int? stars) async {
    if (stars == null) {
      ratings.remove(itemId);
    } else {
      ratings[itemId] = stars;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<(AppServices, _RatedLibrary)> _services({
  Preferences? preferences,
}) async {
  final lib = _RatedLibrary(
    [
      _movie,
      _show,
      _episode(1),
      _episode(2),
      _episode(3),
      _episode(1, season: 2),
    ],
    progress: [
      Progress(
        itemId: 'm-alpha',
        positionMs: 25 * 60000,
        durationMs: 100 * 60000,
        updatedAt: _now,
      ),
    ],
    details: {
      'm-alpha': const ItemDetails(
        tech: TechInfo(
          container: 'matroska,webm',
          sizeBytes: 4 * 1024 * 1024 * 1024,
          videoCodec: 'hevc',
          width: 3840,
          height: 2160,
          hdr: [HdrFormat.dolbyVision],
          filePath: '/media/Movies/Alpha Station.mkv',
        ),
      ),
    },
  );
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: preferences,
    clock: () => _now,
  );
  await s.init();
  s.locale.value = const Locale('en');
  return (s, lib);
}

Future<void> _pump(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  double dpr = 1,
  Section section = Section.movies,
}) async {
  setSurface(t, size, dpr: dpr);
  await t.pumpWidget(testApp(s, formFactor: ff, section: section));
  await settle(t, 8);
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _openFor(
  WidgetTester t,
  LibraryItem item, {
  LibraryItem? show,
  DateTime? continueAt,
}) async {
  final context = t.element(find.byType(AppShell));
  showLibraryItemMenu(
    context,
    item,
    position: const Offset(100, 100),
    show: show,
    continueAt: continueAt,
  );
  await settle(t, 8);
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  for (final (name, ff, size, dpr) in [
    ('phone', FormFactor.phone, const Size(390, 844), 2.0),
    ('desktop', FormFactor.desktop, const Size(1280, 800), 1.0),
    ('tv', FormFactor.tv, const Size(1920, 1080), 1.0),
  ]) {
    testWidgets('$name: «Rate» puts stars on the movie and clears them', (
      t,
    ) async {
      final (s, lib) = await _services();
      await _pump(t, s, ff: ff, size: size, dpr: dpr);
      await _openFor(t, _movie);
      expect(
        find.descendant(
          of: _key('item-menu-rate'),
          matching: find.text(l.libraryMenuRate),
        ),
        findsOneWidget,
      );
      await t.tap(_key('item-menu-rate'));
      await settle(t, 6);
      expect(_key('rate-dialog'), findsOneWidget);
      expect(_key('rate-clear'), findsNothing);
      await t.tap(_key('rate-star-4'));
      await settle(t, 6);
      expect(lib.ratings['m-alpha'], 4);

      // Rated: the entry says so; «Clear rating» takes the stars off.
      await _openFor(t, _movie);
      expect(find.text(l.libraryMenuRated(4)), findsOneWidget);
      await t.tap(_key('item-menu-rate'));
      await settle(t, 6);
      await t.tap(_key('rate-clear'));
      await settle(t, 6);
      expect(lib.ratings, isEmpty);
      await _done(t);
    });
  }

  testWidgets('an episode has no «Rate»; a show has no «File info»', (t) async {
    final (s, _) = await _services();
    await _pump(t, s);
    await _openFor(t, _episode(2), show: _show);
    expect(_key('item-menu-rate'), findsNothing);
    await openMenuMore(t);
    expect(_key('item-menu-fileInfo'), findsOneWidget);
    // A level up, then away.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await _openFor(t, _show);
    expect(_key('item-menu-rate'), findsOneWidget);
    await openMenuMore(t);
    expect(_key('item-menu-fileInfo'), findsNothing);
    await _done(t);
  });

  testWidgets('«File info» shows the container, codec and size', (t) async {
    final (s, _) = await _services();
    await _pump(t, s);
    await _openFor(t, _movie);
    await openMenuMore(t);
    await t.tap(_key('item-menu-fileInfo'));
    await settle(t, 8);
    expect(_key('item-file-info'), findsOneWidget);
    expect(
      t.getTopLeft(find.byType(KPanel).last).dx,
      t.getTopLeft(find.text(l.libraryMenuFileInfo)).dx,
    );
    expect(find.text(l.libraryMenuFileInfo), findsOneWidget);
    expect(find.text('MKV'), findsOneWidget);
    expect(
      find.textContaining('/media/Movies/Alpha Station.mkv'),
      findsWidgets,
    );
    await _done(t);
  });

  testWidgets('«Hide from Continue Watching»: gone until played again', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _pump(t, s, section: Section.home);
    final card = _key('continue-m-alpha');
    expect(card, findsOneWidget);
    await t.ensureVisible(card);
    await settle(t, 2);
    await t.tap(
      find.descendant(of: card, matching: find.byType(KFocusable)).first,
      buttons: kSecondaryButton,
    );
    await settle(t, 6);
    expect(_key('item-menu-hideContinue'), findsOneWidget);
    await t.tap(_key('item-menu-hideContinue'));
    await settle(t, 6);
    expect(card, findsNothing);
    expect(find.text(l.libraryContinueHidden), findsOneWidget);

    // «Undo» puts it back.
    await t.tap(find.text(l.commonUndo));
    await settle(t, 6);
    expect(card, findsOneWidget);

    // Hidden again, then played: back in the row by itself.
    await _openFor(t, _movie, continueAt: _now);
    await t.tap(_key('item-menu-hideContinue'));
    await settle(t, 6);
    expect(card, findsNothing);
    await lib.saveProgress(
      Progress(
        itemId: 'm-alpha',
        positionMs: 30 * 60000,
        durationMs: 100 * 60000,
        updatedAt: _now.add(const Duration(hours: 1)),
      ),
    );
    await settle(t, 8);
    expect(card, findsOneWidget);
    await _done(t);
  });

  testWidgets('a card outside «Continue watching» has no «Hide»', (t) async {
    final (s, _) = await _services();
    await _pump(t, s);
    await _openFor(t, _movie);
    expect(_key('item-menu-hideContinue'), findsNothing);
    await _done(t);
  });

  test('hidden marks are kept per profile and come back when played', () async {
    final prefs = MemoryPreferences();
    var profile = 'a';
    final hidden = ContinueHidden(prefs, profile: () => profile);
    final before = await hidden.hide(_episode(2), _now);
    expect(before, isNull);
    // A show hides by any of its episodes.
    expect(hidden.hides(_episode(3), _now), isTrue);
    expect(
      hidden.hides(_episode(3), _now.add(const Duration(minutes: 1))),
      isFalse,
    );
    expect(hidden.hides(_movie, _now), isFalse);
    profile = 'b';
    expect(hidden.hides(_episode(3), _now), isFalse);
    profile = 'a';
    final again = ContinueHidden(prefs, profile: () => profile);
    await again.load();
    expect(again.hides(_episode(2), _now), isTrue);
    await again.restore(_episode(2), before);
    expect(again.hides(_episode(2), _now), isFalse);
  });

  testWidgets('an episode marks every episode before it, then its season', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _pump(t, s);
    // The first episode has nothing before it.
    await _openFor(t, _episode(1), show: _show);
    expect(_key('item-menu-markPrevious'), findsNothing);
    expect(_key('item-menu-markSeason'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);

    await _openFor(t, _episode(3), show: _show);
    await t.tap(_key('item-menu-markPrevious'));
    await settle(t, 6);
    expect((await lib.progress('e-cosmos-1-1'))?.watched, isTrue);
    expect((await lib.progress('e-cosmos-1-2'))?.watched, isTrue);
    expect((await lib.progress('e-cosmos-1-3'))?.watched, isNot(isTrue));
    expect(find.text(l.showMarkedWatched(2)), findsOneWidget);
    await settle(t, 60);

    await _openFor(t, _episode(3), show: _show);
    await t.tap(_key('item-menu-markSeason'));
    await settle(t, 6);
    expect((await lib.progress('e-cosmos-1-3'))?.watched, isTrue);
    // Another season stays as it was.
    expect((await lib.progress('e-cosmos-2-1'))?.watched, isNot(isTrue));
    await _done(t);
  });

  testWidgets('a saved Twitch stream: its menu plays, opens and copies', (
    t,
  ) async {
    final opened = <Uri>[];
    final open = openExternalLink;
    openExternalLink = (u) async {
      opened.add(u);
      return true;
    };
    addTearDown(() => openExternalLink = open);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    setSurface(t, const Size(1280, 800));
    final archive = FakeTwitchArchive.demo(demoNow);
    final services = await demoServices(twitchArchive: archive);
    await t.pumpWidget(testApp(services, section: Section.twitch));
    await settle(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    // ignore: unawaited_futures
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const TwitchArchiveScreen(refresh: Duration(hours: 1)),
      ),
    );
    await settle(t);
    await t.tap(_key('twitch-archive-tab-recordings'));
    await settle(t);
    final row = _key('twitch-saved-3');
    await t.ensureVisible(row);
    await settle(t, 2);
    await t.longPress(row);
    await settle(t, 6);
    expect(_key('long-press-menu-preview'), findsOneWidget);
    expect(_key('twitch-saved-menu-play'), findsOneWidget);
    expect(_key('twitch-saved-menu-export'), findsOneWidget);
    await t.tap(_key('twitch-saved-menu-openOnTwitch'));
    await settle(t, 6);
    expect(opened, [Uri.parse('https://www.twitch.tv/pixelheron')]);

    await t.tap(row, buttons: kSecondaryButton);
    await settle(t, 6);
    await t.tap(_key('twitch-saved-menu-copyLink'));
    await settle(t, 6);
    expect(copied, 'https://www.twitch.tv/pixelheron');
    expect(find.text(l.twitchLinkCopied), findsOneWidget);

    // «Удалить запись»: a confirmation, then the files go. The «copied»
    // snack bar leaves first (snack bars queue).
    ScaffoldMessenger.of(t.element(row)).clearSnackBars();
    await settle(t, 2);
    await t.tap(row, buttons: kSecondaryButton);
    await settle(t, 6);
    await t.tap(_key('twitch-saved-menu-delete'));
    await settle(t, 6);
    expect(_key('long-press-menu-confirm'), findsOneWidget);
    await t.tap(_key('long-press-menu-confirm-cancel'));
    await settle(t, 6);
    expect(archive.deleted, isEmpty);
    await t.tap(row, buttons: kSecondaryButton);
    await settle(t, 6);
    await t.tap(_key('twitch-saved-menu-delete'));
    await settle(t, 6);
    await t.tap(_key('long-press-menu-confirm-ok'));
    await settle(t, 6);
    expect(archive.deleted, [3]);
    expect(find.text(l.twitchArchiveDeleted), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
