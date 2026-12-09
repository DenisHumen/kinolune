// SPDX-License-Identifier: MPL-2.0
//
// DSN-037: the stills strip in a card's glass preview — where the pictures
// come from (metadata art, then seek-preview frames, nothing remote and no
// file on mobile data) and how the strip behaves (three in view, moves on
// every 2 s in a loop, stops under the pointer and under Reduce Motion).

import 'dart:typed_data';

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
        TrickplayPreview(jpeg: Uint8List(0), imageId: p, positionMs: p),
    ];
  }
}

class _NoArtCache implements ArtworkCache {
  const _NoArtCache(this.has);

  final Set<String> has;

  @override
  String? cached(String url, {int? width}) =>
      has.contains(url) ? '/cache/x.jpg' : null;

  @override
  Future<String?> resolve(String url, {int? width}) async => null;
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
