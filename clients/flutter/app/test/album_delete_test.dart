// SPDX-License-Identifier: MPL-2.0
//
// LIB-029: «Удалить» of a whole album and of a track in the music library.
// On a phone, a computer and a TV: the album menu (UI-063) from a long
// press on an album card with «Удалить» at the bottom, the confirmation
// that lists the files of every track, «В корзину» calling the library
// with all the album's tracks, the album gone from the Library; the album
// page's «Удалить альбом» closing the page; the track menu entry; no entry
// for a read-only source or a kid profile; focus on «Отмена» on a TV.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/files/file_size.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/media_delete_ui.dart';
import 'package:kinolune/screens/music/album_menu.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _album = 'Nocturne Avenue';

enum _Device {
  phone(FormFactor.phone, Size(390, 844), 2),
  desktop(FormFactor.desktop, Size(1280, 800), 1),
  tv(FormFactor.tv, Size(1920, 1080), 1);

  const _Device(this.ff, this.size, this.dpr);
  final FormFactor ff;
  final Size size;
  final double dpr;
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.first);
  await settle(t, 2);
  await t.tap(f.first);
  await settle(t, 8);
}

Future<(AppServices, FakeLibrary)> _services({bool kid = false}) async {
  final s = await demoServices(
    profiles: kid
        ? FakeProfiles(
            profiles: const [
              LibraryProfile(id: 1, syncId: 'p-mia', name: 'Mia', isKid: true),
            ],
          )
        : null,
  );
  s.locale.value = const Locale('en');
  return (s, s.library as FakeLibrary);
}

Future<void> _pumpLibrary(WidgetTester t, AppServices s, _Device d) async {
  setSurface(t, d.size, dpr: d.dpr);
  await t.pumpWidget(testApp(s, formFactor: d.ff, section: Section.music));
  await settle(t, 8);
  await _tap(t, _key('music-tab-library'));
}

/// The ids of the album's tracks in the library.
Future<List<String>> _trackIds(FakeLibrary lib) async => [
  for (final t in await lib.musicTracks().first)
    if (t.item.album == _album) t.id,
];

/// Opens the album menu with a long press on its card.
Future<void> _longPressAlbum(WidgetTester t) async {
  final card = find.text(_album).first;
  await t.ensureVisible(card);
  await settle(t, 2);
  // The card's art sits above its caption: press the cover.
  final art = t.getTopLeft(card) - const Offset(-20, 40);
  await t.longPressAt(art);
  await settle(t, 8);
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  for (final d in _Device.values) {
    testWidgets('${d.name}: the album menu deletes every track', (t) async {
      final (s, lib) = await _services();
      final ids = await _trackIds(lib);
      expect(ids.length, greaterThan(1));
      await _pumpLibrary(t, s, d);
      await _longPressAlbum(t);

      expect(_key('album-menu-play'), findsOneWidget);
      expect(_key('album-menu-delete'), findsOneWidget);
      await _tap(t, _key('album-menu-delete'));

      expect(find.byKey(mediaDeleteDialogKey), findsOneWidget);
      expect(find.text(l.libraryDeleteTitle(_album)), findsOneWidget);
      // Every track file is in the plan.
      expect(
        find.text('${l.libraryDeleteMedia} · ${ids.length}'),
        findsOneWidget,
      );
      // And the space it frees: 40 MB a track.
      expect(find.byKey(mediaDeleteSizeKey), findsOneWidget);
      expect(
        find.text(
          l.libraryDeleteSize(
            fileSize(l, const Locale('en'), ids.length * 40000000),
          ),
        ),
        findsOneWidget,
      );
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
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(t, 6);
        expect(find.byKey(mediaDeleteDialogKey), findsNothing);
        expect(lib.deleteCalls, isEmpty);
        await _longPressAlbum(t);
        await _tap(t, _key('album-menu-delete'));
      }

      await _tap(t, find.byKey(mediaDeleteTrashKey));
      expect(lib.deleteCalls, hasLength(1));
      expect(lib.deleteCalls.single.$1, unorderedEquals(ids));
      expect(lib.deleteCalls.single.$2, false);
      expect(await _trackIds(lib), isEmpty);
      expect(find.text(l.libraryDeleteTrashed), findsOneWidget);
      expect(find.text(_album), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('${d.name}: «Delete album» on the album page', (t) async {
      final (s, lib) = await _services();
      final ids = await _trackIds(lib);
      await _pumpLibrary(t, s, d);
      await _tap(t, find.text(_album));
      expect(find.byKey(albumDeleteKey), findsOneWidget);
      expect(find.text(l.libraryDeleteAlbum), findsOneWidget);
      await _tap(t, find.byKey(albumDeleteKey));
      expect(find.byKey(mediaDeleteDialogKey), findsOneWidget);
      await _tap(t, find.byKey(mediaDeletePermanentKey));
      expect(lib.deleteCalls.single.$1, unorderedEquals(ids));
      expect(lib.deleteCalls.single.$2, true);
      expect(find.text(l.libraryDeleteDone), findsOneWidget);
      // The page of the gone album closed.
      expect(find.byKey(albumDeleteKey), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('the track menu deletes one track', (t) async {
    final (s, lib) = await _services();
    final ids = await _trackIds(lib);
    await _pumpLibrary(t, s, _Device.desktop);
    await _tap(t, find.text(_album));
    final row = _key('track-${ids.first}');
    await t.ensureVisible(row);
    await settle(t, 2);
    await t.longPress(row);
    await settle(t, 8);
    await _tap(t, _key('track-menu-delete'));
    expect(find.byKey(mediaDeleteDialogKey), findsOneWidget);
    await _tap(t, find.byKey(mediaDeleteTrashKey));
    expect(lib.deleteCalls.single.$1, [ids.first]);
    expect(await _trackIds(lib), hasLength(ids.length - 1));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a read-only source: no entry, no button', (t) async {
    final (s, lib) = await _services();
    final ids = await _trackIds(lib);
    lib.readOnlyItems.addAll(ids);
    await _pumpLibrary(t, s, _Device.desktop);
    await _longPressAlbum(t);
    expect(_key('album-menu-play'), findsOneWidget);
    expect(_key('album-menu-delete'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await _tap(t, find.text(_album));
    expect(find.byKey(albumDeleteKey), findsNothing);
    final row = _key('track-${ids.first}');
    await t.ensureVisible(row);
    await settle(t, 2);
    await t.longPress(row);
    await settle(t, 8);
    expect(_key('track-menu-next'), findsOneWidget);
    expect(_key('track-menu-delete'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a kid profile: no entry, no button', (t) async {
    final (s, _) = await _services(kid: true);
    await _pumpLibrary(t, s, _Device.phone);
    await _longPressAlbum(t);
    expect(_key('album-menu-play'), findsOneWidget);
    expect(_key('album-menu-delete'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await _tap(t, find.text(_album));
    expect(find.byKey(albumDeleteKey), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
