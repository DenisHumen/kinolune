// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/ui/scrubber.dart';
import 'package:pa_player/testing.dart';

/// A 2x1 PNG: enough for the image codec in tests.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGP4zwAE/wEHAAH/4iOeWQAAAABJRU5ErkJggg==',
);

class _FakeTrickplay implements TrickplaySource {
  final asked = <Duration>[];
  bool disposed = false;

  @override
  Future<TrickplayFrame?> frameAt(Duration position) async {
    asked.add(position);
    return TrickplayFrame(
      image: Uint8List.fromList(_png),
      imageId: position.inSeconds ~/ 10,
      position: Duration(seconds: position.inSeconds ~/ 10 * 10),
    );
  }

  @override
  void dispose() => disposed = true;
}

Widget _scrubber(TrickplaySource? source) => MaterialApp(
  home: Scaffold(
    backgroundColor: Colors.black,
    body: Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        width: 800,
        child: Scrubber(
          position: Duration.zero,
          duration: const Duration(minutes: 100),
          onSeek: (_) {},
          trickplay: source,
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('dragging shows the preview of the position under the finger', (
    t,
  ) async {
    final source = _FakeTrickplay();
    await t.pumpWidget(_scrubber(source));
    expect(find.byKey(const ValueKey('trickplay-preview')), findsNothing);

    final bar = t.getRect(find.byType(Scrubber));
    final gesture = await t.startGesture(Offset(bar.left + 200, bar.top + 14));
    await gesture.moveBy(const Offset(200, 0));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump();

    // Half of the 800 px bar: 50 of 100 minutes.
    expect(source.asked, isNotEmpty);
    expect(source.asked.last.inMinutes, 50);
    expect(find.byKey(const ValueKey('trickplay-preview')), findsOneWidget);
    expect(find.text('50:00'), findsWidgets);
    expect(find.byType(TrickplayImage), findsOneWidget);

    await gesture.up();
    await t.pump();
    expect(find.byKey(const ValueKey('trickplay-preview')), findsNothing);
  });

  testWidgets('no preview without a source', (t) async {
    await t.pumpWidget(_scrubber(null));
    final bar = t.getRect(find.byType(Scrubber));
    final gesture = await t.startGesture(Offset(bar.left + 100, bar.top + 14));
    await gesture.moveBy(const Offset(100, 0));
    await t.pump();
    expect(find.byKey(const ValueKey('trickplay-preview')), findsNothing);
    await gesture.up();
  });

  testWidgets('the player disposes the source when it closes', (t) async {
    final source = _FakeTrickplay();
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 30),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => PlayerScreen(
                  request: PlayRequest(
                    uri: '/media/movie.mkv',
                    title: 'Movie',
                    trickplay: source,
                  ),
                  onProgress: (_, _) {},
                  engineFactory: ({bool video = true}) => engine,
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(source.disposed, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
    expect(source.disposed, isTrue);
  });
  testWidgets('the preview above the glass bar of the player is not clipped', (
    t,
  ) async {
    // DSN-030 review: in the blur mode PaGlass clips its child, so the
    // bar's glass is a background and the bubble rising above it stays
    // whole (phone drag, desktop hover).
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final source = _FakeTrickplay();
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 100),
    );
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: PlayRequest(
            uri: '/media/movie.mkv',
            title: 'Movie',
            trickplay: source,
          ),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    // The glass is in its blur mode (a ClipRRect around a BackdropFilter).
    final bar = find.byKey(const ValueKey('osd-bar'));
    expect(
      find.descendant(of: bar, matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );

    final scrubber = t.getRect(find.byType(Scrubber));
    final gesture = await t.startGesture(
      Offset(scrubber.left + 40, scrubber.top + 14),
    );
    await gesture.moveBy(const Offset(30, 0));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump();

    final preview = find.byKey(const ValueKey('trickplay-preview'));
    expect(preview, findsOneWidget);
    expect(
      find.ancestor(of: preview, matching: find.byType(ClipRRect)),
      findsNothing,
      reason: 'no glass clip around the bubble',
    );
    final box = t.getRect(preview);
    expect(box.top, lessThan(t.getRect(bar).top), reason: 'above the bar');
    expect(const Offset(0, 0) & const Size(1440, 900), _contains(box));
    await gesture.up();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}

Matcher _contains(Rect inner) => predicate<Rect>(
  (outer) => outer.intersect(inner) == inner,
  'contains $inner',
);
