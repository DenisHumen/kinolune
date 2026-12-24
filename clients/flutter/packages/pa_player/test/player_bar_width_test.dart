// SPDX-License-Identifier: MPL-2.0
//
// BUG-274: every button of the player's bar has room at any window width.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _pip = MethodChannel('test/pip');

void main() {
  testWidgets(
    'the bar fits windows from 420 to 1240 wide',
    (t) async {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _pip,
        (call) async => call.method == 'isSupported' ? true : null,
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          _pip,
          null,
        ),
      );
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final cut = <double>[];
      for (var w = 1240.0; w >= 420; w -= 4) {
        t.view.physicalSize = Size(w, (w * 9 / 16).roundToDouble());
        final engine =
            FakePlayerEngine(loadedDuration: const Duration(minutes: 90))
              ..openChapters = const [
                PlaybackChapter(start: Duration.zero, title: 'One'),
                PlaybackChapter(start: Duration(minutes: 9), title: 'Two'),
              ];
        // A new player for each width: an overflow is told once.
        await t.pumpWidget(
          MaterialApp(
            key: ValueKey(w),
            home: PlayerScreen(
              request: const PlayRequest(uri: '/media/film.mkv', title: 'Film'),
              onProgress: (_, _) {},
              engineFactory: ({bool video = true}) => engine,
              pip: SystemPip(channel: _pip, enabled: true, window: true),
            ),
          ),
        );
        await t.pump(const Duration(milliseconds: 300));
        await t.pump(const Duration(milliseconds: 300));
        for (final key in ['osd-pip', 'osd-fullscreen', 'osd-chapters']) {
          expect(find.byKey(ValueKey(key)), findsOneWidget, reason: '$key $w');
        }
        if (t.takeException() != null) cut.add(w);
      }
      expect(cut, isEmpty);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );
}
