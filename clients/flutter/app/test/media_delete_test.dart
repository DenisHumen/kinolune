// SPDX-License-Identifier: MPL-2.0
//
// LIB-029: «Удалить» of a movie, a show and a season. On a phone, a
// computer and a TV: the entry of the item menu, the confirmation that
// lists the files (a long group collapsed into «и ещё N»), «В корзину»
// and «Удалить насовсем» calling the library with the right flag, the
// library refreshed and the page of a gone item closed, a greyed-out
// entry with «read-only» (and no page button) for a read-only source, no
// entry for a kid profile, focus on «Отмена» on a TV.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/screens/media_delete_ui.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 11, 14, 12);

final _movie = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 1995,
  filePath: '/media/Movies/Alpha Station/Alpha Station.mkv',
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

LibraryItem _episode(int season, int n) => LibraryItem(
  id: 'e-cosmos-$season-$n',
  kind: ItemKind.episode,
  title: 'Episode $n',
  showId: _show.id,
  season: season,
  episode: n,
  filePath: '/media/Shows/Cosmos Bay/Season $season/S0${season}E0$n.mkv',
  durationMs: 40 * 60000,
  addedAt: _now.subtract(const Duration(days: 30)),
);

enum _Device {
  phone(FormFactor.phone, Size(390, 844), 2),
  desktop(FormFactor.desktop, Size(1280, 800), 1),
  tv(FormFactor.tv, Size(1920, 1080), 1);

  const _Device(this.ff, this.size, this.dpr);
  final FormFactor ff;
  final Size size;
  final double dpr;
}

/// Only the [Library] interface: no media delete.
class _NoDeleteLibrary implements Library {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<(AppServices, FakeLibrary)> _services({
  bool kid = false,
  List<LibraryItem> extra = const [],
}) async {
  final lib = FakeLibrary.items([
    _movie,
    _show,
    _episode(1, 1),
    _episode(1, 2),
    _episode(2, 1),
    ...extra,
  ]);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
    profileStore: kid
        ? FakeProfiles(
            profiles: const [
              LibraryProfile(id: 1, syncId: 'p-mia', name: 'Mia', isKid: true),
            ],
          )
        : null,
  );
  await s.init();
  s.locale.value = const Locale('en');
  return (s, lib);
}

Future<void> _pump(WidgetTester t, AppServices s, _Device d) async {
  setSurface(t, d.size, dpr: d.dpr);
  await t.pumpWidget(testApp(s, formFactor: d.ff, section: Section.movies));
  await settle(t, 8);
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _openMenu(WidgetTester t, LibraryItem item) async {
  final context = t.element(find.byType(AppShell));
  showLibraryItemMenu(context, item, position: const Offset(100, 100));
  await settle(t, 8);
}

Future<void> _push(WidgetTester t, Widget page) async {
  final context = t.element(find.byType(AppShell));
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(t, 10);
}

Future<void> _tapEntry(WidgetTester t) async {
  final entry = _key('item-menu-deleteMedia');
  await t.ensureVisible(entry);
  await settle(t, 2);
  await t.tap(entry);
  await settle(t, 8);
}

/// DSN-038: the page's delete entries are in its «•••» menu.
Future<void> _openDetailMenu(WidgetTester t) async {
  final more = find.byKey(detailMoreKey);
  await t.ensureVisible(more);
  await settle(t, 2);
  await t.tap(more);
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  for (final d in _Device.values) {
    testWidgets('${d.name}: the menu entry, the list of files, to the trash', (
      t,
    ) async {
      final (s, lib) = await _services();
      lib.deleteSatellites['m-alpha'] = [
        'media/Movies/Alpha Station/Alpha Station.en.srt',
        'media/Movies/Alpha Station/Alpha Station.nfo',
      ];
      await _pump(t, s, d);
      await _openMenu(t, _movie);
      expect(_key('item-menu-deleteMedia'), findsOneWidget);
      expect(find.text(l.libraryDeleteAction), findsOneWidget);
      await _tapEntry(t);

      expect(find.byKey(mediaDeleteDialogKey), findsOneWidget);
      expect(find.text(l.libraryDeleteTitle('Alpha Station')), findsOneWidget);
      expect(
        find.text('media/Movies/Alpha Station/Alpha Station.mkv'),
        findsOneWidget,
      );
      expect(
        find.text('media/Movies/Alpha Station/Alpha Station.nfo'),
        findsOneWidget,
      );
      expect(_key('media-delete-group-media'), findsOneWidget);
      expect(_key('media-delete-group-satellite'), findsOneWidget);
      expect(find.text(l.libraryDeleteTrashNote), findsOneWidget);
      if (d == _Device.tv) {
        // The remote starts on «Cancel», not on a delete.
        final focused = FocusManager.instance.primaryFocus!.context!;
        expect(
          find
              .ancestor(
                of: find.byElementPredicate((e) => e == focused),
                matching: find.byKey(mediaDeleteCancelKey),
              )
              .evaluate()
              .isNotEmpty,
          isTrue,
        );
        // OK on it closes without deleting.
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(t, 6);
        expect(find.byKey(mediaDeleteDialogKey), findsNothing);
        expect(lib.deleteCalls, isEmpty);
        await _openMenu(t, _movie);
        await _tapEntry(t);
      }

      await t.tap(find.byKey(mediaDeleteTrashKey));
      await settle(t, 8);
      expect(lib.deleteCalls, hasLength(1));
      expect(lib.deleteCalls.single.$1, ['m-alpha']);
      expect(lib.deleteCalls.single.$2, false);
      expect(await lib.item('m-alpha'), isNull);
      expect(find.text(l.libraryDeleteTrashed), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('«Delete permanently» passes permanent', (t) async {
    final (s, lib) = await _services();
    await _pump(t, s, _Device.desktop);
    await _openMenu(t, _movie);
    await _tapEntry(t);
    await t.tap(find.byKey(mediaDeletePermanentKey));
    await settle(t, 8);
    expect(lib.deleteCalls, hasLength(1));
    expect(lib.deleteCalls.single.$1, ['m-alpha']);
    expect(lib.deleteCalls.single.$2, true);
    expect(find.text(l.libraryDeleteDone), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('files another device deleted: the entry can still go', (
    t,
  ) async {
    final (s, lib) = await _services();
    lib.goneItems.add('m-alpha');
    await _pump(t, s, _Device.desktop);
    await _openMenu(t, _movie);
    await _tapEntry(t);
    expect(find.text(l.libraryDeleteNothing), findsOneWidget);
    expect(find.text(l.libraryDeleteTrashNote), findsNothing);
    expect(find.byKey(mediaDeleteTrashKey), findsNothing);
    expect(find.byKey(mediaDeletePermanentKey), findsNothing);
    await t.tap(find.byKey(mediaDeleteForgetKey));
    await settle(t, 8);
    expect(lib.deleteCalls.single.$1, ['m-alpha']);
    expect(find.text(l.libraryDeleteForgotten), findsOneWidget);
    expect(find.text('Alpha Station'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('BUG-486: a scan took the entry first: it is gone, no error', (
    t,
  ) async {
    final (s, lib) = await _services();
    lib.goneItems.add('m-alpha');
    await _pump(t, s, _Device.phone);
    await _openMenu(t, _movie);
    await _tapEntry(t);
    lib.deleteRefusal = () => MediaDeleteException.fromCode('not_found').error;
    await t.tap(find.byKey(mediaDeleteForgetKey));
    await settle(t, 8);
    expect(find.text(l.libraryDeleteForgotten), findsOneWidget);
    expect(find.text(l.libraryDeleteFailed), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a long group is collapsed into «and N more»', (t) async {
    final (s, lib) = await _services();
    lib.deleteSatellites['m-alpha'] = [
      for (var i = 0; i < 8; i++) 'media/Movies/Alpha Station/extra-$i.srt',
    ];
    await _pump(t, s, _Device.phone);
    await _openMenu(t, _movie);
    await _tapEntry(t);
    expect(find.text('media/Movies/Alpha Station/extra-4.srt'), findsOneWidget);
    expect(find.text('media/Movies/Alpha Station/extra-5.srt'), findsNothing);
    expect(find.text(l.libraryDeleteMore(3)), findsOneWidget);
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    expect(lib.deleteCalls, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a read-only source: a greyed-out entry, no button', (t) async {
    final (s, lib) = await _services();
    lib.readOnlyItems.add('m-alpha');
    await _pump(t, s, _Device.desktop);
    await _openMenu(t, _movie);
    expect(_key('item-menu-play'), findsOneWidget);
    // The entry stays, greyed out, with the hint; picking it does nothing.
    expect(_key('item-menu-deleteMedia'), findsOneWidget);
    expect(find.textContaining(l.libraryDeleteReadOnlyNote), findsOneWidget);
    await t.tap(_key('item-menu-deleteMedia'), warnIfMissed: false);
    await settle(t, 6);
    expect(find.byKey(mediaDeleteDialogKey), findsNothing);
    expect(lib.deleteCalls, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await _push(t, MovieDetailScreen(item: _movie));
    expect(find.byKey(detailPlayKey), findsOneWidget);
    // DSN-038, BUG-129: «Удалить» stays the last entry of «•••», greyed
    // out with the reason; picking it does nothing.
    await _openDetailMenu(t);
    expect(find.byKey(detailFixMatchKey), findsOneWidget);
    expect(find.byKey(detailDeleteKey), findsOneWidget);
    expect(find.textContaining(l.libraryDeleteReadOnlyNote), findsOneWidget);
    await t.tap(find.byKey(detailDeleteKey), warnIfMissed: false);
    await settle(t, 6);
    expect(find.byKey(mediaDeleteDialogKey), findsNothing);
    expect(lib.deleteCalls, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await t.pumpWidget(const SizedBox());
  });

  test('a library without media delete: no entry', () async {
    final lib = _NoDeleteLibrary();
    expect(mediaDeleteOf(lib), isNull);
    expect(await canDeleteMedia(lib, _movie), isFalse);
  });

  test('core error codes: only read_only is a read-only source', () {
    expect(
      MediaDeleteException.fromCode('read_only').error,
      MediaDeleteError.readOnly,
    );
    expect(
      MediaDeleteException.fromCode('delete_off').error,
      MediaDeleteError.off,
    );
    expect(
      MediaDeleteException.fromCode('signed_out').error,
      MediaDeleteError.signedOut,
    );
    // BUG-904: the folder the server cannot write to.
    String? folder(String code, String message) =>
        MediaDeleteException.fromCode(code, message).folder;
    expect(folder('read_only', 'read_only: folder=/media/a: b'), '/media/a: b');
    expect(folder('read_only', 'read_only: folder='), isNull);
    expect(folder('read_only', 'read_only: the source keeps'), isNull);
    expect(folder('denied', 'read_only: folder=/media'), isNull);
    // A refused sign-in is not a read-only source.
    expect(
      MediaDeleteException.fromCode('denied').error,
      MediaDeleteError.denied,
    );
    expect(
      MediaDeleteException.fromCode('unavailable').error,
      MediaDeleteError.unavailable,
    );
    expect(
      MediaDeleteException.fromCode('file_in_use').error,
      MediaDeleteError.inUse,
    );
    expect(MediaDeleteException.fromCode('io').error, MediaDeleteError.other);
  });

  // BUG-204: a file open on the server is not an unreachable source.
  for (final d in _Device.values) {
    for (final locale in ['en', 'ru', 'uk']) {
      testWidgets('${d.name}, $locale: a busy file says so and is retried', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(locale));
        final (s, lib) = await _services();
        s.locale.value = Locale(locale);
        lib.busyDeletes = 2;
        await _pump(t, s, d);
        await _openMenu(t, _movie);
        await _tapEntry(t);
        await t.tap(find.byKey(mediaDeleteTrashKey));
        await settle(t, 8);
        expect(find.byKey(mediaDeleteInUseKey), findsOneWidget);
        expect(find.text(l.libraryDeleteInUseTitle), findsOneWidget);
        expect(find.text(l.libraryDeleteInUse), findsOneWidget);
        expect(find.text(l.libraryDeleteFailed), findsNothing);
        // Still busy, then free. The remote starts on «Повторить».
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(t, 8);
        expect(find.byKey(mediaDeleteInUseKey), findsOneWidget);
        await t.tap(find.byKey(mediaDeleteRetryKey));
        await settle(t, 8);
        expect(find.byKey(mediaDeleteInUseKey), findsNothing);
        expect(find.text(l.libraryDeleteTrashed), findsOneWidget);
        expect(lib.deleteCalls, hasLength(3));
        await t.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('a busy file: cancel keeps the film', (t) async {
    final (s, lib) = await _services();
    lib.busyDeletes = 1;
    await _pump(t, s, _Device.desktop);
    await _openMenu(t, _movie);
    await _tapEntry(t);
    await t.tap(find.byKey(mediaDeletePermanentKey));
    await settle(t, 8);
    await t.tap(find.text(l.commonCancel));
    await settle(t, 8);
    expect(find.byKey(mediaDeleteInUseKey), findsNothing);
    expect(lib.deleteCalls, hasLength(1));
    expect(await lib.item(_movie.id), isNotNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('an episode from the menu: only its file goes', (t) async {
    final (s, lib) = await _services();
    final episode = _episode(2, 1);
    await _pump(t, s, _Device.phone);
    await _openMenu(t, episode);
    expect(_key('item-menu-deleteMedia'), findsOneWidget);
    await _tapEntry(t);
    expect(find.text(l.libraryDeleteTitle('Episode 1')), findsOneWidget);
    await t.tap(find.byKey(mediaDeleteTrashKey));
    await settle(t, 8);
    expect(lib.deleteCalls.single.$1, ['e-cosmos-2-1']);
    expect(lib.deleteCalls.single.$2, false);
    expect(await lib.item('e-cosmos-2-1'), isNull);
    expect(await lib.item('e-cosmos-1-1'), isNotNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a show from the menu: every episode is in the plan', (t) async {
    final (s, lib) = await _services();
    await _pump(t, s, _Device.desktop);
    await _openMenu(t, _show);
    expect(_key('item-menu-deleteMedia'), findsOneWidget);
    await _tapEntry(t);
    expect(find.text(l.libraryDeleteTitle('Cosmos Bay')), findsOneWidget);
    for (final f in ['S01E01.mkv', 'S01E02.mkv', 'S02E01.mkv']) {
      expect(
        find.descendant(
          of: find.byKey(mediaDeleteDialogKey),
          matching: find.textContaining(f),
        ),
        findsOneWidget,
      );
    }
    await t.tap(find.byKey(mediaDeletePermanentKey));
    await settle(t, 8);
    expect(lib.deleteCalls.single.$1, ['s-cosmos']);
    expect(lib.deleteCalls.single.$2, true);
    expect(await lib.item('s-cosmos'), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the Specials tab: the title names the tab', (t) async {
    final (s, lib) = await _services(extra: [_episode(0, 1)]);
    await _pump(t, s, _Device.desktop);
    await _push(t, ShowDetailScreen(show: _show, initialSeason: 0));
    await _openDetailMenu(t);
    final season = find.byKey(showSeasonDeleteKey);
    await t.ensureVisible(season);
    await settle(t, 2);
    await t.tap(season);
    await settle(t, 8);
    expect(
      find.text(l.libraryDeleteTitle('Cosmos Bay · ${l.showSpecials}')),
      findsOneWidget,
    );
    expect(
      find.text(l.libraryDeleteTitle('Cosmos Bay · ${l.showSeason(0)}')),
      findsNothing,
    );
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    expect(lib.deleteCalls, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a kid profile: no entry', (t) async {
    final (s, _) = await _services(kid: true);
    expect(s.profileControl.restricted, isTrue);
    await _pump(t, s, _Device.phone);
    await _openMenu(t, _movie);
    expect(_key('item-menu-play'), findsOneWidget);
    expect(_key('item-menu-deleteMedia'), findsNothing);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the movie page: delete closes the page', (t) async {
    final (s, lib) = await _services();
    await _pump(t, s, _Device.desktop);
    await _push(t, MovieDetailScreen(item: _movie));
    await _openDetailMenu(t);
    final button = find.byKey(detailDeleteKey);
    await t.ensureVisible(button);
    await settle(t, 2);
    await t.tap(button);
    await settle(t, 8);
    await t.tap(find.byKey(mediaDeleteTrashKey));
    await settle(t, 10);
    expect(lib.deleteCalls.single.$1, ['m-alpha']);
    expect(find.byType(MovieDetailScreen), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the show page: a season, then the whole show', (t) async {
    final (s, lib) = await _services();
    await _pump(t, s, _Device.desktop);
    await _push(t, ShowDetailScreen(show: _show, initialSeason: 1));

    // The season tab: its episodes only, the page stays.
    await _openDetailMenu(t);
    final season = find.byKey(showSeasonDeleteKey);
    await t.ensureVisible(season);
    await settle(t, 2);
    await t.tap(season);
    await settle(t, 8);
    Finder inDialog(String text) => find.descendant(
      of: find.byKey(mediaDeleteDialogKey),
      matching: find.textContaining(text),
    );
    expect(inDialog('S01E01.mkv'), findsOneWidget);
    expect(inDialog('S01E02.mkv'), findsOneWidget);
    expect(inDialog('S02E01.mkv'), findsNothing);
    await t.tap(find.byKey(mediaDeleteTrashKey));
    await settle(t, 10);
    expect(lib.deleteCalls.single.$1, ['e-cosmos-1-1', 'e-cosmos-1-2']);
    expect(await lib.item('e-cosmos-1-1'), isNull);
    expect(await lib.item('e-cosmos-2-1'), isNotNull);
    expect(find.byType(ShowDetailScreen), findsOneWidget);

    // One season left: no season entry, the show goes with the page.
    await _openDetailMenu(t);
    expect(find.byKey(showSeasonDeleteKey), findsNothing);
    final whole = find.byKey(detailDeleteKey);
    await t.ensureVisible(whole);
    await settle(t, 2);
    await t.tap(whole);
    await settle(t, 8);
    await t.tap(find.byKey(mediaDeleteTrashKey));
    await settle(t, 10);
    expect(lib.deleteCalls.last.$1, ['s-cosmos']);
    expect(await lib.item('s-cosmos'), isNull);
    expect(find.byType(ShowDetailScreen), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('read-only found out on delete: a snackbar, nothing goes', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _pump(t, s, _Device.phone);
    await _openMenu(t, _movie);
    await _tapEntry(t);
    // The source turned read-only after the menu was opened.
    lib.readOnlyItems.add('m-alpha');
    await t.tap(find.byKey(mediaDeleteTrashKey));
    await settle(t, 8);
    expect(find.text(l.libraryDeleteReadOnly), findsOneWidget);
    expect(await lib.item('m-alpha'), isNotNull);
    await t.pumpWidget(const SizedBox());
  });
}
