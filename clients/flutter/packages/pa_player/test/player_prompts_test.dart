// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: what the player asks stands above its controls, whatever their
// height is (a TV, large text), in a face of the theme, and an error is
// alone on the screen.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/video/player_prompts.dart';
import 'package:pa_player/testing.dart';

const _intro = SkipSegment(
  kind: SkipKind.intro,
  start: Duration(seconds: 30),
  end: Duration(seconds: 90),
);

Finder _key(String k) => find.byKey(ValueKey(k));

Future<(FakePlayerEngine, PlayerScreenState)> _open(
  WidgetTester t, {
  required Size size,
  bool tv = false,
  double text = 1,
  SkipMode mode = SkipMode.button,
}) async {
  t.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final engine = FakePlayerEngine(loadedDuration: const Duration(minutes: 30));
  await t.pumpWidget(
    MaterialApp(
      home: PlayerScreen(
        tvLayout: tv,
        request: const PlayRequest(
          uri: '/m/1.mkv',
          title: 'E1',
          startPositionMs: 31000,
          skipSegments: [_intro],
        ),
        onProgress: (_, _) {},
        engineFactory: ({bool video = true}) => engine,
        skipMode: mode,
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 400));
  return (engine, t.state<PlayerScreenState>(find.byType(PlayerScreen)));
}

Future<void> _wait(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

UpNextItem _next({bool picture = true}) => UpNextItem(
  request: const PlayRequest(
    uri: '/m/2.mkv',
    title: 'A very long name of the next episode of a show',
  ),
  onProgress: (_, _) {},
  picture: picture ? (_) => const ColoredBox(color: Colors.teal) : null,
);

void main() {
  for (final (name, size, tv, text) in [
    ('phone', const Size(390, 844), false, 1.0),
    // Wider than a real one: the letters of the test font are square.
    ('phone, large text', const Size(430, 860), false, 2.0),
    ('phone on its side', const Size(844, 390), false, 1.0),
    ('computer', const Size(1440, 900), false, 1.0),
    ('TV', const Size(960, 540), true, 1.0),
    ('TV, large text', const Size(960, 540), true, 1.3),
  ]) {
    testWidgets('prompts stand above the controls: $name', (t) async {
      final (_, state) = await _open(t, size: size, tv: tv, text: text);
      state.osd.show();
      await _wait(t);
      final play = t.getRect(_key('osd-play'));
      final skip = t.getRect(_key('osd-skip-segment'));
      expect(skip.bottom, lessThanOrEqualTo(play.top + 1), reason: '$play');
      expect(skip.right, lessThanOrEqualTo(size.width));

      state.upNext.show(_next());
      await _wait(t);
      expect(_key('osd-skip-segment'), findsNothing);
      final card = t.getRect(_key('up-next'));
      expect(card.bottom, lessThanOrEqualTo(play.top + 1));
      expect(card.top, greaterThanOrEqualTo(0));
      expect(t.takeException(), isNull);

      // Without the controls it comes down.
      state.osd.hide();
      await _wait(t);
      expect(t.getRect(_key('up-next')).bottom, greaterThan(card.bottom));
      await _close(t);
    });
  }

  testWidgets('the ring counts the seconds of the next episode', (t) async {
    final (_, state) = await _open(t, size: const Size(1280, 800));
    state.upNext.show(_next());
    await _wait(t, 2);
    double progress() => t.widget<PromptButton>(_key('up-next-play')).progress!;
    expect(progress(), closeTo(0, .11));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(progress(), closeTo(.5, .11));
    await _close(t);
  });

  testWidgets('the capsule of an automatic skip fills', (t) async {
    final (engine, _) = await _open(
      t,
      size: const Size(1280, 800),
      mode: SkipMode.auto,
    );
    engine.advance(const Duration(milliseconds: 100));
    await _wait(t, 2);
    double fill() => t
        .widget<AnimatedFractionallySizedBox>(_key('osd-skip-fill'))
        .widthFactor!;
    final first = fill();
    engine.advance(const Duration(seconds: 1));
    await _wait(t, 2);
    expect(fill(), greaterThan(first));
    await _close(t);
  });

  testWidgets('an error is alone on the screen', (t) async {
    final (engine, state) = await _open(
      t,
      size: const Size(960, 540),
      tv: true,
    );
    state.osd.show();
    await _wait(t);
    engine.emit(
      (s) => s.copyWith(
        error: const PlaybackError(PlaybackErrorCode.openFailed, 'gone'),
      ),
    );
    await _wait(t);
    expect(_key('player-error'), findsOneWidget);
    expect(_key('osd-skip-segment'), findsNothing);
    expect(t.widget<AnimatedOpacity>(_key('osd')).opacity, 0);
    // The one action has the focus.
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await _wait(t);
    expect(engine.calls.where((c) => c.startsWith('open:')).length, 2);
    await _close(t);
  });
}
