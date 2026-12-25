// SPDX-License-Identifier: MPL-2.0
//
// Music and audiobooks in «glass and light» (DSN-054): every page of the
// section with real covers (painted here, of no real album) and with drawn
// ones, what is playing with its queue, lyrics and chapters, the mini player
// in its three sizes, the sheets, the empty, loading and quiet states and
// the film strip of the mini player growing into its page. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set; without it the walk through the
// pages is checked. Refraction needs Impeller:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/listening_screenshots_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAmbientLight,
        PaAmbientMode,
        PaLiquidGlass,
        PaPerformanceProfile,
        PaRoomField,
        PaRoomShader,
        PaSpectral;
import 'package:pa_player/pa_player.dart' show LyricsFullscreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5),
  ('tv', FormFactor.tv, Size(960, 540), 2),
];

const _min = 60 * 1000;

/// Paints a cover of soft shapes in [colours] on [ground].
Future<File> _paint(
  Directory dir,
  String name,
  Color ground,
  List<Color> colours,
  int seed,
) async {
  const s = 900.0;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(const Rect.fromLTWH(0, 0, s, s), Paint()..color = ground);
  final r = math.Random(seed);
  for (final (i, c) in colours.indexed) {
    final at = Offset(r.nextDouble() * s, r.nextDouble() * s);
    canvas.drawCircle(
      at,
      s * (.42 - i * .05),
      Paint()
        ..color = c
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 26.0 + i * 38),
    );
  }
  final arc = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 5
    ..color = const Color(0xCCFFFFFF);
  final c = Offset(s * (.35 + r.nextDouble() * .3), s * .55);
  for (var i = 0; i < 5; i++) {
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: 120.0 + i * 46),
      r.nextDouble() * 6,
      1.4 + r.nextDouble() * 2,
      false,
      arc..color = Color.fromRGBO(255, 255, 255, .85 - i * .15),
    );
  }
  final image = await recorder.endRecording().toImage(s.toInt(), s.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File('${dir.path}/$name.png');
  return file..writeAsBytesSync(data!.buffer.asUint8List());
}

late Directory _dir;
final _covers = <String, String>{};

/// The demo library with a cover file for each album; «Paper Planets» has
/// none and gets the drawn one.
class _Library extends FakeLibrary implements LibraryLyrics {
  _Library(super.items) : super.items();

  @override
  Future<TrackLyricsFiles?> trackLyrics(String uri) async =>
      const TrackLyricsFiles(lrc: _lyrics);

  static Future<FakeLibrary> make() async {
    final demo = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final lib = _Library([
      for (final t in await demo.tracks().first) _with(t, _covers[t.album]),
    ]);
    final tracks = await lib.musicTracks().first;
    // Something was listened to: the shelves of Home.
    for (final (i, album) in const [
      'Quiet Machines',
      'Analog Dawn',
      'Paper Planets',
      'Tides & Tunnels',
      'Nocturne Avenue',
    ].indexed) {
      final of = [
        for (final t in tracks)
          if (t.item.album == album) t,
      ];
      for (final t in of.take(1 + i)) {
        for (var n = 0; n <= i; n++) {
          await lib.recordTrackPlay(t.id);
        }
      }
    }
    // Music of every album: four covers in one.
    final walk = await lib.createMusicPlaylist('Evening walk');
    for (final n in [0, 1]) {
      for (final album in _covers.keys.take(4)) {
        final of = tracks.where((t) => t.item.album == album);
        await lib.addToMusicPlaylist(walk.id, of.elementAt(n).id);
      }
    }
    await lib.createMusicPlaylist('Focus');
    lib
      ..addServerMusicPlaylist('On the road', 'Navidrome', [
        for (final t in tracks.take(9)) t.id,
      ])
      ..audiobookList.value = _books();
    return lib;
  }
}

/// A library that is still being read.
class _Unread extends FakeLibrary {
  _Unread(super.items) : super.items();

  @override
  Stream<List<MusicTrack>> musicTracks() =>
      StreamController<List<MusicTrack>>.broadcast().stream;
}

LibraryItem _with(LibraryItem i, String? cover) => LibraryItem(
  id: i.id,
  kind: i.kind,
  title: i.title,
  year: i.year,
  posterUrl: cover,
  filePath: i.filePath,
  durationMs: i.durationMs,
  addedAt: i.addedAt,
  artist: i.artist,
  album: i.album,
  trackNumber: i.trackNumber,
);

Audiobook _book(
  String key,
  String title,
  String author,
  int chapters,
  int minutes, {
  double heard = 0,
  String? cover,
  String? description,
  String? series,
}) {
  final each = minutes * _min ~/ chapters;
  return Audiobook(
    key: 'file:$key',
    title: title,
    author: author,
    narrator: 'Ilya Gromov',
    series: series,
    seriesNumber: series == null ? null : 2,
    sourceId: 1,
    relPath: 'Audiobooks/$title',
    coverUri: cover,
    description: description,
    durationMs: each * chapters,
    parts: [
      LibraryItem(
        id: 'part-$key',
        kind: ItemKind.track,
        title: title,
        filePath: '/media/Audiobooks/$title.m4b',
        durationMs: each * chapters,
      ),
    ],
    chapters: [
      for (var n = 0; n < chapters; n++)
        BookChapter(
          title: const [
            'The letter',
            'North by the old road',
            'A lamp in the window',
            'What the keeper knew',
            'Low water',
            'The second letter',
          ][n % 6],
          part: 0,
          startMs: n * each,
          bookStartMs: n * each,
          durationMs: each,
        ),
    ],
    progress: heard <= 0
        ? null
        : BookProgress(
            positionMs: (each * chapters * heard).round(),
            durationMs: each * chapters,
            finished: heard >= 1,
            updatedAt: DateTime(2026, 11, 14, 19 - chapters % 7),
          ),
  );
}

List<Audiobook> _books() => [
  _book(
    'a',
    'The House by the Lighthouse',
    'Anna Severova',
    12,
    540,
    heard: .37,
    cover: _covers['book-1'],
    series: 'Northern Stories',
    description:
        'The keeper of a lighthouse on a northern island receives letters '
        'that nobody could have sent. He looks for the sender among '
        'fishermen, meteorologists and old maps while the winter cuts the '
        'island off from the mainland. The closer the answer, the less sure '
        'he is that he wants to know it. A quiet story about memory, '
        'loneliness and the light left on for others.',
  ),
  _book(
    'b',
    'The Clockmaker',
    'Peter Lansky',
    8,
    410,
    heard: .8,
    cover: _covers['book-2'],
  ),
  _book('c', 'Salt Roads', 'Mira Holt', 20, 700),
  _book('d', 'A Short History of Fog', 'E. Marlowe', 9, 300, heard: 1),
];

const _lyrics = '''
[00:00.50]The avenue is quiet now
[00:06.00]The last tram folds its light
[00:12.00]And someone leaves a window lit
[00:18.00]To keep the street in sight
[00:24.00]We count the lamps along the way
[00:30.00]And lose them, one by one
[00:36.00]The night is only half a day
[00:42.00]That waits to be begun
[00:48.00]The avenue is quiet now
[00:54.00]The rain has learned our names
''';

Future<AppServices> _services({FakeLibrary? library}) async {
  final s = await demoServices(
    library: library ?? await _Library.make(),
    engineFactory: ({bool video = true}) => FakePlayerEngine(
      loadedDuration: const Duration(minutes: 3, seconds: 5),
    ),
  );
  return s;
}

Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: t.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final file = File('$dir/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!);
}

/// Real time for decoders and the light, a few rounds.
Future<void> _load(WidgetTester t) async {
  await precacheScreen(t);
  for (var i = 0; i < 9; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 90)),
    );
    await settle(t, 4);
  }
}

Future<void> _done(WidgetTester t, AppServices s) async {
  s.music.pause();
  if (s.audiobooks.player.book != null) s.audiobooks.player.pause();
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tap(WidgetTester t, Finder f) async {
  // The middle of the page: at its edge the bar of a TV lies over it.
  await Scrollable.ensureVisible(t.element(f.first), alignment: .5);
  await settle(t, 4);
  await t.tap(f.hitTestable().first, warnIfMissed: false);
  await settle(t, 24);
}

/// Presses [arrow] until the remote stands on a widget whose key begins
/// with [key].
Future<void> _aim(
  WidgetTester t,
  LogicalKeyboardKey arrow,
  String key, {
  int most = 9,
}) async {
  bool there() {
    var hit = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      final k = e.widget.key;
      hit = k is ValueKey<String> && k.value.startsWith(key);
      return !hit;
    });
    return hit;
  }

  for (var i = 0; i < most && !there(); i++) {
    await pressKey(t, arrow);
    await settle(t, 6);
  }
  expect(there(), isTrue, reason: 'the remote never came to $key');
  await _load(t);
}

/// Back to the start of the page: far rows and the header are not built.
Future<void> _top(WidgetTester t) async {
  for (final e in pageScrollables().hitTestable().evaluate()) {
    ((e as StatefulElement).state as ScrollableState).position.jumpTo(0);
  }
  await settle(t, 6);
}

/// Plays the first album at 18.5 s.
Future<void> _play(AppServices s, {bool drawn = false}) async {
  final tracks = await libraryMusic(s.library).musicTracks().first;
  final of = tracks
      .where(
        (x) => x.item.album == (drawn ? 'Paper Planets' : 'Nocturne Avenue'),
      )
      .toList();
  await s.music.play([
    for (final x in of) musicRequest(x),
  ], source: QueueSource(of.first.item.album!));
  s.music.seek(const Duration(seconds: 26));
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    PaRoomField.synchronous = true;
    _dir = Directory.systemTemp.createTempSync('kinolune-covers');
    Color c(int v) => Color(0xFF000000 | v);
    for (final (i, (name, ground, colours)) in [
      ('Nocturne Avenue', c(0x120A2E), [c(0xE0457B), c(0x4A2BD6), c(0xFFB05C)]),
      ('Tides & Tunnels', c(0x052430), [c(0x0FA3B1), c(0xF7A072), c(0x0B5C7A)]),
      ('Analog Dawn', c(0x3A1206), [c(0xFF7A3D), c(0xF9C74F), c(0xB5179E)]),
      ('Quiet Machines', c(0x23262B), [c(0x9AA3AD), c(0x5B636D), c(0xE4E8EC)]),
      ('book-1', c(0x0B1D33), [c(0x2F6FB0), c(0xF2C14E), c(0x16324F)]),
      ('book-2', c(0x2B1508), [c(0xB5651D), c(0x5E2A0C), c(0xF0C98B)]),
    ].indexed) {
      _covers[name] = (await _paint(_dir, 'c$i', ground, colours, i + 3)).path;
    }
  });
  tearDownAll(() {
    try {
      _dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows keeps a decoded file open for a while.
    }
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  void shot(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;

    Future<AppServices> open(
      WidgetTester t, {
      Section section = Section.music,
      FakeLibrary? library,
      Locale locale = const Locale('en'),
      PaPerformanceProfile performance = PaPerformanceProfile.full,
      bool playing = false,
      bool drawn = false,
      bool quiet = false,
    }) async {
      setSurface(t, size, dpr: dpr);
      final s = await _services(library: library);
      s.locale.value = locale;
      if (quiet) await s.setReduceTransparencyMode(ReduceTransparencyMode.on);
      if (playing) await _play(s, drawn: drawn);
      await t.pumpWidget(
        testApp(s, formFactor: ff, section: section, performance: performance),
      );
      await settle(t, 20);
      await _load(t);
      return s;
    }

    shot('the pages of music, $name', (t) async {
      final s = await open(t);
      await _frame(t, 'music-home-$name');
      if (tv) {
        await pressKey(t, LogicalKeyboardKey.arrowDown, times: 3);
        await _load(t);
        await _frame(t, 'music-home-row-$name');
        // Back to the bar: the page follows the remote, not a finger.
        await pressKey(t, LogicalKeyboardKey.arrowUp, times: 5);
        await _load(t);
      } else {
        await t.drag(
          pageScrollables().first,
          Offset(0, -size.height * .6),
          warnIfMissed: false,
        );
        await settle(t, 12);
        await _load(t);
        await _frame(t, 'music-home-scrolled-$name');
      }
      for (final section in [
        'albums',
        'artists',
        'tracks',
        'playlists',
        'genres',
      ]) {
        await _top(t);
        await _tap(t, _key('music-section-$section'));
        await _load(t);
        await _frame(t, 'music-$section-$name');
      }
      await _done(t, s);
    });

    shot('album, artist, playlist, $name', (t) async {
      final s = await open(t);
      await _tap(t, _key('music-section-albums'));
      await _load(t);
      await _tap(t, find.text('Nocturne Avenue'));
      await _load(t);
      await _frame(t, 'album-$name');
      if (tv) {
        await _aim(t, LogicalKeyboardKey.arrowDown, 'track-');
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await _load(t);
        await _frame(t, 'album-row-$name');
        await pressKey(t, LogicalKeyboardKey.arrowUp, times: 3);
        await _load(t);
      }
      await _top(t);
      await _tap(t, _key('detail-more'));
      await _frame(t, 'album-menu-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 14);
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 24);
      await _tap(t, find.text('Paper Planets'));
      await _load(t);
      await _frame(t, 'album-drawn-$name');
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 24);
      await _top(t);
      await _tap(t, _key('music-section-artists'));
      await _tap(t, find.text('Mara Quill'));
      await _load(t);
      await _frame(t, 'artist-$name');
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 24);
      await _top(t);
      await _tap(t, _key('music-section-playlists'));
      await _tap(t, find.text('On the road'));
      await _load(t);
      await _frame(t, 'playlist-$name');
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 24);
      await _top(t);
      await _tap(t, find.text('Evening walk'));
      await _load(t);
      await _frame(t, 'playlist-covers-$name');
      await _done(t, s);
    });

    shot('windows with fields, no books, being read, $name', (t) async {
      var s = await open(t, locale: const Locale('ru'));
      await _tap(t, _key('music-section-playlists'));
      await _tap(t, _key('music-playlist-new'));
      await _load(t);
      await _frame(t, 'playlist-new-ru-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 20);
      await _tap(t, _key('music-smart-new'));
      await _load(t);
      await _frame(t, 'smart-new-ru-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 20);
      await _done(t, s);
      final demo = FakeLibrary.demo(scanStepDelay: Duration.zero);
      s = await open(
        t,
        section: Section.audiobooks,
        library: FakeLibrary.items(await demo.movies().first),
        locale: const Locale('uk'),
      );
      await _frame(t, 'books-empty-uk-$name');
      await _done(t, s);
      s = await open(t, library: _Unread(await demo.movies().first));
      await _frame(t, 'music-loading-$name');
      await _done(t, s);
    });

    shot('what is playing, $name', (t) async {
      final s = await open(t, playing: true);
      await _frame(t, 'mini-$name');
      await _tap(t, tv ? _key('mini-player-tv') : _key('bar-title'));
      await _load(t);
      await settle(t, 30);
      await _frame(t, 'playing-$name');
      if (tv) {
        await _aim(t, LogicalKeyboardKey.arrowRight, 'music-handoff-button');
        await _frame(t, 'playing-devices-$name');
      }
      await _tap(t, _key('np-show-queue'));
      await _load(t);
      await _frame(t, 'playing-queue-$name');
      if (tv) {
        await _aim(t, LogicalKeyboardKey.arrowUp, 'queue-');
        await _frame(t, 'playing-queue-row-$name');
      }
      await _tap(t, _key('np-lyrics'));
      await _load(t);
      await _frame(t, 'playing-lyrics-$name');
      await _tap(t, _key('np-lyrics-fullscreen'));
      await _load(t);
      expect(find.byType(LyricsFullscreen), findsOneWidget);
      await _frame(t, 'lyrics-$name');
      await _done(t, s);
    });

    shot('a drawn cover plays, paused, $name', (t) async {
      final s = await open(t, playing: true, drawn: true);
      await _tap(t, tv ? _key('mini-player-tv') : _key('bar-title'));
      s.music.pause();
      await settle(t, 30);
      await _load(t);
      await _frame(t, 'playing-drawn-paused-$name');
      await _done(t, s);
    });

    shot('audiobooks, $name', (t) async {
      final s = await open(t, section: Section.audiobooks);
      await _frame(t, 'books-$name');
      if (tv) {
        await t.scrollUntilVisible(
          _key('audiobook-card-0'),
          200,
          scrollable: pageScrollables().first,
        );
      }
      await _tap(t, tv ? _key('audiobook-card-0') : _key('cover-hero-art'));
      await _load(t);
      await _frame(t, 'book-$name');
      await _tap(t, _key('audiobook-listen'));
      await _load(t);
      await settle(t, 30);
      await _frame(t, 'book-player-$name');
      await _tap(t, _key('book-chapters'));
      await _load(t);
      await _frame(t, 'book-chapters-$name');
      if (tv) {
        await _aim(t, LogicalKeyboardKey.arrowUp, 'book-chapter-');
        await _frame(t, 'book-chapters-row-$name');
      }
      await _tap(t, _key('book-chapters'));
      await _tap(t, _key('book-speed'));
      await _load(t);
      if (tv) {
        // Opened with a remote, not with a finger: the focus shows.
        await pressKey(t, LogicalKeyboardKey.arrowRight);
      }
      await _frame(t, 'book-speed-sheet-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 20);
      await _tap(t, _key('book-sleep'));
      await _load(t);
      if (tv) {
        // Opened with a remote, not with a finger: the focus shows.
        await pressKey(t, LogicalKeyboardKey.arrowDown);
      }
      await _frame(t, 'book-sleep-sheet-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 20);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle(t, 30);
      await _load(t);
      await _frame(t, 'book-mini-$name');
      await _done(t, s);
    });

    shot('nothing yet, loading, quiet, $name', (t) async {
      // Films, but no music.
      final demo = FakeLibrary.demo(scanStepDelay: Duration.zero);
      final nothing = FakeLibrary.items(await demo.movies().first);
      var s = await open(t, library: nothing);
      await _frame(t, 'music-empty-$name');
      await _done(t, s);
      // As in the app: «Reduce transparency» turns the light off.
      PaAmbientLight.forceMode = null;
      s = await open(t, playing: true, quiet: true, locale: const Locale('uk'));
      await _frame(t, 'quiet-music-uk-$name');
      await _tap(t, tv ? _key('mini-player-tv') : _key('bar-title'));
      await _load(t);
      await _frame(t, 'quiet-playing-uk-$name');
      await _done(t, s);
      PaAmbientLight.forceMode = PaAmbientMode.still;
      s = await open(
        t,
        playing: true,
        performance: PaPerformanceProfile.reduced,
        locale: const Locale('ru'),
      );
      await _frame(t, 'weak-music-ru-$name');
      await _tap(t, tv ? _key('mini-player-tv') : _key('bar-title'));
      await _load(t);
      await _frame(t, 'weak-playing-ru-$name');
      await _done(t, s);
    });
  }

  for (final (name, ff, size, dpr) in _targets) {
    if (name == 'tablet') continue;
    shot('strip: the mini player grows into its page, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await _services();
      await _play(s);
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.music));
      await settle(t, 20);
      await _load(t);
      final bar = ff == FormFactor.tv
          ? _key('mini-player-tv')
          : _key('bar-title');
      // Once for the pictures, then for the camera.
      await _tap(t, bar);
      await _load(t);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle(t, 30);
      await t.tap(bar);
      await t.pump();
      for (var i = 0; i < 12; i++) {
        await _frame(t, 'strip-playing-$name/${i.toString().padLeft(2, '0')}');
        await t.pump(const Duration(milliseconds: 45));
      }
      await _done(t, s);
    });

    shot('strip: an album opens from its cover, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await _services();
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.music));
      await settle(t, 20);
      await _tap(t, _key('music-section-albums'));
      await _load(t);
      final card = find.text('Tides & Tunnels');
      await _tap(t, card);
      await _load(t);
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 30);
      await t.tap(card.first);
      await t.pump();
      for (var i = 0; i < 12; i++) {
        await _frame(t, 'strip-album-$name/${i.toString().padLeft(2, '0')}');
        await t.pump(const Duration(milliseconds: 45));
      }
      await _done(t, s);
    });
  }

  // A phone on its side, a small one with large Ukrainian text.
  shot('a phone on its side', (t) async {
    setSurface(t, const Size(844, 390), dpr: 2);
    final s = await _services();
    await _play(s);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t, 20);
    await _load(t);
    await _frame(t, 'music-home-side');
    await _tap(t, _key('bar-title'));
    await _load(t);
    await _frame(t, 'playing-side');
    await _done(t, s);
  });

  shot('an album on a phone on its side', (t) async {
    setSurface(t, const Size(844, 390), dpr: 2);
    final s = await _services();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t, 20);
    await _load(t);
    await _tap(t, _key('music-section-albums'));
    await _load(t);
    await _tap(t, find.text('Nocturne Avenue').first);
    await _load(t);
    await _frame(t, 'album-side');
    await _done(t, s);
  });

  shot('large text on a small phone', (t) async {
    setSurface(t, const Size(360, 720), dpr: 2);
    final s = await _services();
    s.locale.value = const Locale('uk');
    await _play(s);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t, 20);
    await _load(t);
    await _frame(t, 'large-music-uk');
    await _tap(t, _key('bar-title'));
    await _load(t);
    await _frame(t, 'large-playing-uk');
    await _done(t, s);
  });
}
