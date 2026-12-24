// SPDX-License-Identifier: MPL-2.0
//
// BUG-293: the time and the chapter under the pointer stand above the player
// bar. They lay over its buttons: white on the white play button.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _chapters = [
  PlaybackChapter(start: Duration.zero, title: 'Start'),
  PlaybackChapter(start: Duration(minutes: 5), title: 'Middle'),
];

void main() {
  for (final (name, size, tv, text) in [
    ('computer', const Size(1280, 800), false, 1.0),
    ('computer, large text', const Size(1280, 800), false, 2.0),
    ('phone', const Size(390, 844), false, 1.0),
    ('TV', const Size(1920, 1080), true, 1.0),
  ]) {
    testWidgets('the seek preview clears the bar: $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 20),
      )..openChapters = _chapters;
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(text)),
            child: child!,
          ),
          home: PlayerScreen(
            request: const PlayRequest(uri: '/a.mkv', title: 'Film'),
            onProgress: (_, _) {},
            engineFactory: ({bool video = true}) => engine,
            tvLayout: tv,
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));

      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: size.center(Offset.zero));
      await mouse.moveTo(size.center(const Offset(0, 5)));
      await t.pump(const Duration(milliseconds: 500));
      await mouse.moveTo(
        t.getCenter(find.byKey(const ValueKey('osd-scrubber'))),
      );
      await t.pump(const Duration(milliseconds: 100));

      final label = find.byKey(const ValueKey('scrubber-preview-label'));
      expect(t.widget<Text>(label).data, contains('Middle'));
      final bar = t.getRect(find.byKey(const ValueKey('osd-bar')));
      final at = t.getRect(label);
      expect(at.bottom, lessThan(bar.top));
      expect(bar.top - at.bottom, lessThan(24), reason: 'close to the bar');

      await mouse.moveTo(size.center(Offset.zero));
      await t.pump(const Duration(milliseconds: 100));
      expect(label, findsNothing);

      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    });
  }
}
