// SPDX-License-Identifier: MPL-2.0
//
// DSN-037: the stills strip in a card's glass preview — where the pictures
// come from (metadata art, then seek-preview frames, nothing remote and no
// file on mobile data) and how the strip behaves (three in view, moves on
// every 2 s in a loop, stops under the pointer and under Reduce Motion).

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/widgets/artwork.dart' show Artwork, kDemoArtScheme;
import 'package:kinolune/widgets/preview_stills.dart';
import 'package:material_ui/material_ui.dart';

const _strip = ValueKey('card-preview-stills');

/// The demo library plus seek previews: one frame per position asked.
class _FramesLibrary extends FakeLibrary implements LibraryPreviewFrames {
  _FramesLibrary.demo() : super.demo(scanStepDelay: Duration.zero);

  final asked = <List<int>>[];

  @override
  Future<List<TrickplayPreview>> previewFrames(
    LibraryItem item,
    List<int> positionsMs, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    asked.add(positionsMs);
    return [
      for (final p in positionsMs)
        TrickplayPreview(
          jpeg: Uint8List.fromList([1, 2, 3]),
          imageId: p,
          positionMs: p,
        ),
    ];
  }
}

/// Seek previews that never come in time.
class _SlowLibrary extends FakeLibrary implements LibraryPreviewFrames {
  _SlowLibrary.demo() : super.demo(scanStepDelay: Duration.zero);

  @override
  Future<List<TrickplayPreview>> previewFrames(
    LibraryItem item,
    List<int> positionsMs, {
    Duration timeout = const Duration(seconds: 3),
  }) async => throw TimeoutException('slow share');
}

/// A 400 × 200 PNG sheet of 2 × 2 tiles: red, green / blue, white.
Future<Uint8List> _sheet() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  const colors = [
    Color(0xFFFF0000),
    Color(0xFF00FF00),
    Color(0xFF0000FF),
    Color(0xFFFFFFFF),
  ];
  for (var i = 0; i < 4; i++) {
    canvas.drawRect(
      Rect.fromLTWH((i % 2) * 200.0, (i ~/ 2) * 100.0, 200, 100),
      Paint()..color = colors[i],
    );
  }
  final image = await recorder.endRecording().toImage(400, 200);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Size and the colour of the middle pixel of the picture [bytes].
Future<(int, int, int)> _probe(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  final rgba = (await image.toByteData())!;
  final at = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
  final rgb = rgba.getUint32(at) >> 8;
  final out = (image.width, image.height, rgb);
  image.dispose();
  return out;
}

class _NoArtCache implements ArtworkCache {
  const _NoArtCache(this.has);

  final Set<String> has;

  @override
  String? cached(String url, {int? width}) =>
      has.contains(url) ? '/cache/x.jpg' : null;

  @override
  Future<String?> resolve(String url, {int? width}) async => null;

  @override
  String? cachedScreen(String url, {required int width}) => null;

  @override
  Future<String?> resolveScreen(String url, {required int width}) async => null;
}

LibraryItem _movie({String? backdrop = '${kDemoArtScheme}backdrop'}) =>
    LibraryItem(
      id: 'movie-x',
      kind: ItemKind.movie,
      title: 'X',
      filePath: '/media/x.mkv',
      durationMs: 100 * 60000,
      backdropUrl: backdrop,
    );

List<PreviewStill> _art(int n) => [
  for (var i = 0; i < n; i++) PreviewArt('${kDemoArtScheme}still', 'seed-$i'),
];

Widget _host(Widget child, {bool reduceMotion = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(800, 600),
      disableAnimations: reduceMotion,
    ),
    child: Scaffold(
      body: Center(child: SizedBox(width: 284, child: child)),
    ),
  ),
);

/// Seeds of the tiles in view, left to right.
List<String> _seeds(WidgetTester t) {
  final tiles = t
      .widgetList<Positioned>(
        find.descendant(
          of: find.byKey(_strip),
          matching: find.byType(Positioned),
        ),
      )
      .toList();
  final arts = t
      .widgetList<Artwork>(
        find.descendant(of: find.byKey(_strip), matching: find.byType(Artwork)),
      )
      .toList();
  return [
    for (var i = 0; i < tiles.length; i++)
      if ((tiles[i].left ?? 0) >= 0 && (tiles[i].left ?? 0) < 284) arts[i].seed,
  ];
}

void main() {
  setUp(PreviewStillsStrip.clearCache);

  test('frame positions skip the first and last 10 %', () {
    final p = previewFramePositions(100000, 4);
    expect(p, hasLength(4));
    expect(p.first, greaterThanOrEqualTo(10000));
    expect(p.last, lessThanOrEqualTo(90000));
    expect(p, orderedEquals([...p]..sort()));
  });

  test('spreadOver picks evenly and keeps short lists', () {
    expect(spreadOver([1, 2], 6), [1, 2]);
    expect(spreadOver(List.generate(12, (i) => i), 6), [0, 2, 4, 6, 8, 10]);
  });

  test('a show: its backdrop and episode stills, at most six', () async {
    final library = _FramesLibrary.demo();
    final shows = await library.shows().first;
    final stills = await loadPreviewStills(library, shows.first);
    expect(stills.length, inInclusiveRange(2, previewStillsMax));
    expect(stills.every((s) => s is PreviewArt), isTrue);
    // Episodes have no frames asked for a show.
    expect(library.asked, isEmpty);
  });

  test('the TV plaque shows the backdrop itself: not in the strip', () async {
    final library = _FramesLibrary.demo();
    final show = (await library.shows().first).first;
    final stills = await loadPreviewStills(library, show, withBackdrop: false);
    expect(stills, isNotEmpty);
    expect(
      stills.whereType<PreviewArt>().any((a) => a.seed == show.id),
      isFalse,
    );
    final movie = await loadPreviewStills(
      library,
      _movie(),
      withBackdrop: false,
    );
    expect(movie.every((s) => s is PreviewFrame), isTrue);
  });

  test('a movie: the backdrop topped up with frames of its file', () async {
    final library = _FramesLibrary.demo();
    final stills = await loadPreviewStills(library, _movie());
    expect(stills, hasLength(previewStillsMax));
    expect(stills.first, isA<PreviewArt>());
    expect(stills.skip(1).every((s) => s is PreviewFrame), isTrue);
    expect(library.asked.single, hasLength(previewStillsMax - 1));
  });

  test('mobile data: no file opened, only art on the device', () async {
    final library = _FramesLibrary.demo();
    const cached = 'https://image.tmdb.org/t/p/w780/cached.jpg';
    const remote = 'https://image.tmdb.org/t/p/w780/remote.jpg';
    expect(
      await loadPreviewStills(
        library,
        _movie(backdrop: remote),
        metered: true,
        cache: const _NoArtCache({cached}),
      ),
      isEmpty,
    );
    final stills = await loadPreviewStills(
      library,
      _movie(backdrop: cached),
      metered: true,
      cache: const _NoArtCache({cached}),
    );
    expect(stills.single, isA<PreviewArt>());
    expect(library.asked, isEmpty);
  });

  test('frames that ran out of time: the answer is incomplete', () async {
    var incomplete = false;
    final stills = await loadPreviewStills(
      _SlowLibrary.demo(),
      _movie(),
      onIncomplete: () => incomplete = true,
    );
    expect(incomplete, isTrue);
    expect(stills.single, isA<PreviewArt>());
  });

  testWidgets('a tile of a sheet: a small picture of the tile alone', (
    t,
  ) async {
    final out = await t.runAsync(() async {
      final sheet = await _sheet();
      final small = await previewTileThumbnails([
        TrickplayPreview(
          jpeg: sheet,
          imageId: 3,
          positionMs: 10000,
          cropX: 200,
          cropWidth: 200,
          cropHeight: 100,
        ),
        // The same sheet: its bytes came with the first tile.
        TrickplayPreview(
          jpeg: Uint8List(0),
          imageId: 3,
          positionMs: 20000,
          cropY: 100,
          cropWidth: 200,
          cropHeight: 100,
        ),
        // No bytes for this sheet at all: left out.
        TrickplayPreview(
          jpeg: Uint8List(0),
          imageId: 4,
          positionMs: 30000,
          cropWidth: 200,
          cropHeight: 100,
        ),
      ], width: 100);
      return [
        for (final f in small) (f.isTile, f.positionMs, await _probe(f.jpeg)),
      ];
    });
    expect(out, [
      (false, 10000, (100, 50, 0x00FF00)),
      (false, 20000, (100, 50, 0x0000FF)),
    ]);
  });

  testWidgets('TV: the stills are looked up once the focus rests', (t) async {
    var calls = 0;
    Future<List<PreviewStill>> load(LibraryItem _) async {
      calls++;
      return _art(3);
    }

    await t.pumpWidget(
      _host(
        PreviewStillsStrip(
          item: _movie(),
          delay: previewStillsRestDelay,
          loader: load,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 1000));
    // The focus moves on: nothing was looked up.
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
    expect(calls, 0);
    await t.pumpWidget(
      _host(
        PreviewStillsStrip(
          item: _movie(),
          delay: previewStillsRestDelay,
          loader: load,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 1600));
    await t.pump(const Duration(milliseconds: 500));
    expect(calls, 1);
    expect(find.byKey(_strip), findsOneWidget);
  });

  testWidgets('a failed lookup is not remembered', (t) async {
    var calls = 0;
    Future<List<PreviewStill>> load(LibraryItem _) async {
      if (calls++ == 0) throw TimeoutException('cold share');
      return _art(3);
    }

    await t.pumpWidget(_host(PreviewStillsStrip(item: _movie(), loader: load)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(_strip), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(_host(PreviewStillsStrip(item: _movie(), loader: load)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(calls, 2);
    expect(find.byKey(_strip), findsOneWidget);
  });

  testWidgets('one still: no strip', (t) async {
    await t.pumpWidget(
      _host(PreviewStillsStrip(item: _movie(), loader: (_) async => _art(1))),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(_strip), findsNothing);
  });

  testWidgets('three in view, moves on every 2 s in a loop', (t) async {
    await t.pumpWidget(
      _host(PreviewStillsStrip(item: _movie(), loader: (_) async => _art(5))),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(_strip), findsOneWidget);
    expect(_seeds(t), ['seed-0', 'seed-1', 'seed-2']);
    await t.pump(const Duration(milliseconds: 1600));
    await t.pump(const Duration(seconds: 1));
    expect(_seeds(t), ['seed-1', 'seed-2', 'seed-3']);
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 1000));
      await t.pump(const Duration(milliseconds: 1000));
    }
    // Five steps: round the loop to the start.
    expect(_seeds(t), ['seed-0', 'seed-1', 'seed-2']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the pointer over the strip stops it', (t) async {
    await t.pumpWidget(
      _host(PreviewStillsStrip(item: _movie(), loader: (_) async => _art(6))),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(t.getCenter(find.byKey(_strip)));
    await t.pump();
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(_seeds(t), ['seed-0', 'seed-1', 'seed-2']);
    // Away again: it moves on.
    await mouse.moveTo(Offset.zero);
    await t.pump();
    await t.pump(const Duration(milliseconds: 2100));
    await t.pump(const Duration(seconds: 1));
    expect(_seeds(t), ['seed-1', 'seed-2', 'seed-3']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Reduce Motion: the strip stands still', (t) async {
    await t.pumpWidget(
      _host(
        PreviewStillsStrip(item: _movie(), loader: (_) async => _art(6)),
        reduceMotion: true,
      ),
    );
    await t.pump();
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(find.byKey(_strip), findsOneWidget);
    expect(_seeds(t), ['seed-0', 'seed-1', 'seed-2']);
  });

  testWidgets('two stills: both in view, standing still', (t) async {
    await t.pumpWidget(
      _host(PreviewStillsStrip(item: _movie(), loader: (_) async => _art(2))),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(_strip), findsOneWidget);
    expect(_seeds(t), ['seed-0', 'seed-1']);
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(_seeds(t), ['seed-0', 'seed-1']);
  });

  testWidgets('golden: the strip of six', (t) async {
    await t.pumpWidget(
      _host(
        RepaintBoundary(
          child: PreviewStillsStrip(
            item: _movie(),
            loader: (_) async => _art(6),
          ),
        ),
        reduceMotion: true,
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await expectLater(
      find.byKey(_strip),
      matchesGoldenFile('goldens/preview_stills_strip.png'),
    );
  });
}
