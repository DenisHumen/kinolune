// SPDX-License-Identifier: MPL-2.0
//
// Music library (MUS-004): golden images of the music Home, the Library
// (albums), an album page (two discs, FLAC 24/96) and an artist page on the
// four densities, plus the chips, discs and play counting. Like
// test/home_golden_test.dart they use the default test font. Refresh
// deliberately:
//   flutter test --update-goldens test/music_golden_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/music/music_widgets.dart' show TrackTile;
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Taps [f] where a person would: scrolled into sight first.
Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.first);
  await settle(t, 4);
  await t.tap(f.first);
  await settle(t, 10);
}

/// Opens the filters and picks [chip] (DSN-054: one button, a glass menu).
Future<void> _filter(WidgetTester t, String chip) async {
  await _tap(t, find.byKey(const ValueKey('music-filters')));
  await _tap(t, find.byKey(ValueKey('music-chip-$chip')));
}

Future<void> _openLibrary(WidgetTester t) =>
    _tap(t, find.byKey(const ValueKey('music-section-albums')));

final _flows = <String, Future<void> Function(WidgetTester)>{
  'home': (_) async {},
  'library': _openLibrary,
  'album': (t) => _tap(t, find.text('Nocturne Avenue')),
  'artist': (t) async {
    await _openLibrary(t);
    await _tap(t, find.byKey(const ValueKey('music-section-artists')));
    await _tap(t, find.text('Mara Quill'));
  },
};

void main() {
  final densities = <(String, FormFactor, Size)>[
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('tablet', FormFactor.phone, const Size(820, 1180)),
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('tv', FormFactor.tv, const Size(960, 540)),
  ];
  for (final (name, ff, size) in densities) {
    for (final MapEntry(key: screen, value: flow) in _flows.entries) {
      testWidgets('music $screen on $name', (t) async {
        setSurface(t, size);
        final services = await demoServices();
        await t.pumpWidget(
          testApp(services, formFactor: ff, section: Section.music),
        );
        await settle(t);
        await flow(t);
        await expectLater(
          find.byKey(screenshotKey),
          matchesGoldenFile('goldens/music_${screen}_$name.png'),
        );
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }

  testWidgets('chips filter the albums', (t) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    await t.pumpWidget(testApp(services, section: Section.music));
    await settle(t);
    await _openLibrary(t);
    expect(find.text('Paper Planets'), findsWidgets);
    expect(find.text('Tides & Tunnels'), findsWidgets);

    // Hi-Res: more than 48 kHz or more than 16 bits.
    await _filter(t, 'hiRes');
    expect(find.text('Nocturne Avenue'), findsOneWidget);
    expect(find.text('Tides & Tunnels'), findsOneWidget);
    expect(find.text('Analog Dawn'), findsNothing);
    expect(find.text('Paper Planets'), findsNothing);
    // The picked one stays in sight; a touch takes it off.
    await _tap(t, find.byKey(const ValueKey('music-picked-hiRes')));
    expect(find.byKey(const ValueKey('music-picked-hiRes')), findsNothing);
    expect(find.text('Analog Dawn'), findsOneWidget);

    // Lossless leaves out the MP3 album; Downloaded the network one.
    await _filter(t, 'lossless');
    expect(find.text('Paper Planets'), findsNothing);
    expect(find.text('Analog Dawn'), findsOneWidget);
    await _filter(t, 'downloaded');
    expect(find.text('Tides & Tunnels'), findsNothing);
    expect(find.text('Quiet Machines'), findsOneWidget);

    // Genres and composers come from the tags.
    await _tap(t, find.byKey(const ValueKey('music-section-genres')));
    expect(find.text('Ambient'), findsOneWidget);
    expect(find.text('Folk'), findsNothing, reason: 'filtered out');
    await _tap(t, find.byKey(const ValueKey('music-section-composers')));
    expect(find.text('E. Marlowe'), findsOneWidget);
  });

  testWidgets('TV: the cover of an album stands still beside its songs '
      '(DSN-071)', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final services = await demoServices();
    await t.pumpWidget(
      testApp(services, formFactor: FormFactor.tv, section: Section.music),
    );
    await settle(t);
    await _tap(t, find.text('Nocturne Avenue'));
    await settle(t, 10);
    expect(t.takeException(), isNull);
    final title = find.byKey(const ValueKey('music-header-title'));
    final rows = find.byType(TrackTile);
    final at = t.getRect(title);
    expect(t.getRect(rows.first).left, greaterThan(at.left + 280));
    await capture(t, 'dsn-071-album');
    // «Right» goes to the songs, down the list the cover keeps its place.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 2);
    for (var i = 0; i < 12; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
    }
    expect(t.getRect(title), at);
    await capture(t, 'dsn-071-album-down');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('TV: from the songs of an album back to its buttons, and to the '
      'same song again (BUG-815)', (t) async {
    // As wide as a TV, and as a screen that stands upright.
    for (final size in const [Size(960, 540), Size(540, 960)]) {
      setSurface(t, size, dpr: 2);
      final services = await demoServices();
      await t.pumpWidget(
        testApp(services, formFactor: FormFactor.tv, section: Section.music),
      );
      await settle(t);
      await _tap(t, find.text('Nocturne Avenue'));
      await settle(t, 10);
      FocusNode on() => FocusManager.instance.primaryFocus!;
      Future<void> press(LogicalKeyboardKey key) async {
        await t.sendKeyEvent(key);
        await settle(t, 3);
      }

      bool inSongs() =>
          on().context!.findAncestorWidgetOfExactType<TrackTile>() != null;
      final play = on();
      expect(inSongs(), isFalse, reason: '$size');
      for (var i = 0; i < 6 && !inSongs(); i++) {
        await press(LogicalKeyboardKey.arrowRight);
      }
      expect(inSongs(), isTrue, reason: '$size: into the songs');
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.arrowDown);
      final song = on();
      await press(LogicalKeyboardKey.arrowLeft);
      expect(inSongs(), isFalse, reason: '$size: back to the buttons');
      await press(LogicalKeyboardKey.arrowRight);
      expect(on(), same(song), reason: '$size: the same song');
      await press(LogicalKeyboardKey.arrowLeft);
      for (var i = 0; i < 6 && on() != play; i++) {
        await press(LogicalKeyboardKey.arrowLeft);
      }
      expect(on(), same(play), reason: '$size: along the buttons');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }
  });

  testWidgets('album page: format badge, discs; playing counts', (t) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    final lib = services.library as FakeLibrary;
    await t.pumpWidget(testApp(services, section: Section.music));
    await settle(t);
    await _tap(t, find.text('Nocturne Avenue'));
    expect(find.text('FLAC 24/96'), findsOneWidget);
    expect(find.text('Disc 1'), findsOneWidget);
    expect(find.text('Disc 2'), findsOneWidget);

    final before = await lib.musicTracks().first;
    final first = before.firstWhere(
      (x) =>
          x.item.album == 'Nocturne Avenue' &&
          x.discNumber == 1 &&
          x.item.trackNumber == 1,
    );
    await _tap(t, find.text('Play'));
    final after = await lib.musicTracks().first;
    expect(
      after.firstWhere((x) => x.id == first.id).playCount,
      first.playCount + 1,
    );
    services.music.pause();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('album and artist pages show MusicBrainz data (META-021)', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    await t.pumpWidget(testApp(services, section: Section.music));
    await settle(t);
    await _tap(t, find.text('Nocturne Avenue'));
    expect(
      find.text(
        'Jazz, Soul Jazz  ·  Lantern Street Records  ·  First released 2019',
      ),
      findsOneWidget,
    );
    await _tap(t, find.byKey(const ValueKey('music-album-artist')));
    expect(
      find.text('Group  ·  XW  ·  Since 2012  ·  Jazz, Soul Jazz'),
      findsOneWidget,
    );
    await expectLater(
      find.byKey(screenshotKey),
      matchesGoldenFile('goldens/music_artist_musicbrainz_desktop.png'),
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
