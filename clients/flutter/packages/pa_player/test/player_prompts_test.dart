// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: what the player asks stands above its controls, whatever their
// height is (a TV, large text), in a face of the theme, and an error is
// alone on the screen.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/video/player_prompts.dart';
import 'package:pa_player/src/video/tv/tv_next.dart';
import 'package:pa_player/testing.dart';

const _intro = SkipSegment(
  kind: SkipKind.intro,
  start: Duration(seconds: 30),
  end: Duration(seconds: 90),
);

/// The letters of the test font are square: at this scale the buttons are as
/// wide as in the app and stand in one row.
const _narrow = .6;

Finder _key(String k) => find.byKey(ValueKey(k));

Future<(FakePlayerEngine, PlayerScreenState)> _open(
  WidgetTester t, {
  required Size size,
  bool tv = false,
  double text = 1,
  SkipMode mode = SkipMode.button,
  List<SkipSegment> segments = const [_intro],
  bool next = false,
  ValueNotifier<bool>? gamepad,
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
        gamepad: gamepad,
        request: PlayRequest(
          uri: '/m/1.mkv',
          title: 'E1',
          startPositionMs: 31000,
          skipSegments: segments,
        ),
        onProgress: (_, _) {},
        engineFactory: ({bool video = true}) => engine,
        loadNext: next ? () async => _next() : null,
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

Future<void> _press(WidgetTester t, LogicalKeyboardKey k) async {
  await t.sendKeyEvent(k);
  await _wait(t, 3);
}

int _opened(FakePlayerEngine e) =>
    e.calls.where((c) => c.startsWith('open:')).length;

/// The key of the prompt's button that has the focus.
String? _lit() {
  final at = FocusManager.instance.primaryFocus?.context;
  // The next episode of a TV is one capsule (DSN-068).
  final key =
      at?.findAncestorWidgetOfExactType<PromptButton>()?.key ??
      at?.findAncestorWidgetOfExactType<TvNextCapsule>()?.key;
  return key is ValueKey<String> ? key.value : null;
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
  for (final tv in [false, true]) {
    testWidgets('a film after a film is not an episode (BUG-689), tv: $tv', (
      t,
    ) async {
      final (_, state) = await _open(t, size: const Size(1280, 720), tv: tv);
      const l = PaPlayerStrings.en;
      for (final (episode, said) in [
        (true, l.nextEpisode),
        (false, l.upNext),
      ]) {
        state.upNext.show(
          UpNextItem(
            request: const PlayRequest(uri: '/m/2.mkv', title: 'Two'),
            onProgress: (_, _) {},
            episode: episode,
          ),
        );
        await _wait(t);
        if (tv) {
          expect(
            t.widget<TvNextCapsule>(find.byType(TvNextCapsule)).heading,
            said,
          );
        }
        expect(
          find.text(l.nextEpisode),
          tv && episode ? findsWidgets : findsNothing,
        );
      }
      await _close(t);
    });
  }

  testWidgets('a TV: the sign on «Skip» is of what is in the hands', (t) async {
    final gamepad = ValueNotifier(false);
    addTearDown(gamepad.dispose);
    final (_, state) = await _open(
      t,
      size: const Size(960, 540),
      tv: true,
      gamepad: gamepad,
    );
    state.osd.hide();
    await _wait(t);
    expect(_key('osd-skip-segment'), findsOneWidget);
    expect(find.text('OK'), findsOneWidget);
    expect(_key('osd-pad-sign'), findsNothing);
    // It is taken while the offer stands.
    gamepad.value = true;
    await _wait(t, 2);
    expect(find.text('OK'), findsNothing);
    expect(_key('osd-pad-sign'), findsOneWidget);
    if (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] case final dir?) {
      final box = t.renderObject<RenderRepaintBoundary>(
        find
            .ancestor(
              of: _key('osd-skip-segment'),
              matching: find.byType(RepaintBoundary),
            )
            .last,
      );
      await t.runAsync(() async {
        final image = await box.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/pad-sign.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }
    gamepad.value = false;
    await _wait(t, 2);
    expect(find.text('OK'), findsOneWidget);
    await _close(t);
  });

  testWidgets('BUG-691: the lit skip button is round without glass', (t) async {
    // No blur, as on a TV box.
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final (_, state) = await _open(t, size: const Size(960, 540), tv: true);
    state.osd.hide();
    await _wait(t);
    final button = _key('osd-skip-segment');
    final at = t.getRect(
      find.descendant(of: button, matching: find.byType(ClipRRect)).first,
    );
    final box = t.renderObject<RenderRepaintBoundary>(
      find.ancestor(of: button, matching: find.byType(RepaintBoundary)).last,
    );
    await t.runAsync(() async {
      final image = await box.toImage();
      final px = (await image.toByteData())!;
      int red(Offset p) =>
          px.getUint8((p.dy.floor() * image.width + p.dx.floor()) * 4);
      expect(red(at.centerLeft + const Offset(8, 0)), greaterThan(200));
      for (final corner in [
        at.topLeft + const Offset(2, 2),
        at.topRight + const Offset(-3, 2),
        at.bottomLeft + const Offset(2, -3),
        at.bottomRight + const Offset(-3, -3),
      ]) {
        expect(red(corner), lessThan(80), reason: '$corner');
      }
      image.dispose();
    });
    await _close(t);
  });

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
      if (tv) {
        // DSN-068: one layer at a time, the panel has «Skip» of its own.
        expect(_key('osd-skip-segment'), findsNothing);
        expect(_key('osd-skip-now'), findsOneWidget);
        state.osd.hide();
        await _wait(t);
        final skip = t.getRect(_key('osd-skip-segment'));
        expect(skip.bottom, lessThanOrEqualTo(size.height));
        expect(skip.right, lessThanOrEqualTo(size.width));
        state.osd.show();
        await _wait(t);
      } else {
        final skip = t.getRect(_key('osd-skip-segment'));
        expect(skip.bottom, lessThanOrEqualTo(play.top + 1), reason: '$play');
        expect(skip.right, lessThanOrEqualTo(size.width));
      }

      state.upNext.show(_next());
      await _wait(t);
      expect(_key('osd-skip-segment'), findsNothing);
      final card = t.getRect(_key('up-next'));
      expect(card.bottom, lessThanOrEqualTo(play.top + 1));
      expect(card.top, greaterThanOrEqualTo(0));
      expect(t.takeException(), isNull);

      // Without the controls it comes down on a TV; elsewhere it must not
      // jump from under the pointer that brings them back.
      state.osd.hide();
      await _wait(t);
      expect(
        t.getRect(_key('up-next')).bottom,
        tv ? greaterThan(card.bottom) : card.bottom,
      );
      await _close(t);
    });
  }

  for (final (name, size) in [
    ('phone', const Size(390, 844)),
    ('computer', const Size(1440, 900)),
  ]) {
    testWidgets('an open panel keeps the prompts waiting: $name', (t) async {
      final (_, state) = await _open(t, size: size);
      state.osd.openPanel(OsdPanel.audio);
      await _wait(t);
      expect(_key('osd-skip-segment'), findsNothing);
      state.closePanel();
      await _wait(t);
      expect(_key('osd-skip-segment'), findsOneWidget);

      state.upNext.show(_next());
      state.osd.openPanel(OsdPanel.audio);
      await _wait(t);
      expect(_key('up-next'), findsNothing);
      final left = state.upNext.remaining;
      await _wait(t, 30);
      expect(state.upNext.remaining, left);
      state.closePanel();
      await _wait(t, 15);
      expect(_key('up-next'), findsOneWidget);
      expect(state.upNext.remaining, lessThan(left));
      await _close(t);
    });
  }

  testWidgets('the end of an episode closes the panel', (t) async {
    final (engine, state) = await _open(
      t,
      size: const Size(390, 844),
      next: true,
    );
    state.osd.openPanel(OsdPanel.audio);
    await _wait(t);
    engine.finish();
    await _wait(t);
    expect(state.osd.panel, OsdPanel.none);
    expect(_key('up-next'), findsOneWidget);
    await _close(t);
  });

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
    await _press(t, LogicalKeyboardKey.enter);
    expect(_opened(engine), 2);
    await _close(t);
  });

  testWidgets('an error keeps its button past the hiding of the controls', (
    t,
  ) async {
    final (engine, state) = await _open(
      t,
      size: const Size(960, 540),
      tv: true,
      text: _narrow,
    );
    // Some engines go on saying «playing» after the error.
    engine.emit(
      (s) => s.copyWith(
        playing: true,
        error: const PlaybackError(PlaybackErrorCode.openFailed, 'gone'),
      ),
    );
    await _wait(t, 80);
    expect(_lit(), 'player-error-retry');
    // Between the buttons and back.
    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(_lit(), 'player-error-back');
    await _press(t, LogicalKeyboardKey.arrowLeft);
    expect(_lit(), 'player-error-retry');
    await _press(t, LogicalKeyboardKey.select);
    expect(_opened(engine), 2);

    // It plays after all: the remote is with the player again.
    engine.emit((s) => s.copyWith(playing: true, clearError: true));
    await _wait(t);
    expect(_key('player-error'), findsNothing);
    expect(state.osd.visible, isTrue);
    final at = engine.state.value.position;
    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(engine.state.value.position, greaterThan(at));
    // And the controls hide by themselves as before.
    await _wait(t, 60);
    expect(state.osd.visible, isFalse);
    await _close(t);
  });

  group('the next episode with a remote', () {
    Future<(FakePlayerEngine, PlayerScreenState)> card(
      WidgetTester t, {
      List<SkipSegment> segments = const [],
    }) async {
      final r = await _open(
        t,
        size: const Size(960, 540),
        tv: true,
        text: _narrow,
        segments: segments,
      );
      r.$2.osd.show();
      r.$2.upNext.show(_next());
      await _wait(t, 3);
      return r;
    }

    testWidgets('it is lit, OK plays', (t) async {
      final (engine, state) = await card(t);
      expect(_lit(), 'up-next-play');
      await _press(t, LogicalKeyboardKey.select);
      expect(state.request.uri, '/m/2.mkv');
      expect(_opened(engine), 2);
      await _close(t);
    });

    testWidgets('it is one capsule, the arrows lead the film', (t) async {
      final (engine, state) = await card(t);
      expect(_key('up-next-cancel'), findsNothing);
      state.osd.hide();
      await _wait(t);
      expect(_lit(), 'up-next-play');
      final size = t.getSize(_key('up-next-play'));
      expect(size.width, 280);
      final at = engine.state.value.position;
      await _press(t, LogicalKeyboardKey.arrowRight);
      expect(engine.state.value.position, greaterThan(at));
      expect(_opened(engine), 1);
      await _close(t);
    });

    testWidgets('Back cancels, the controls are a step below', (t) async {
      final (engine, state) = await card(t);
      await _press(t, LogicalKeyboardKey.arrowDown);
      expect(_lit(), isNot(startsWith('up-next')));
      // OK presses what is lit there.
      final playing = engine.state.value.playing;
      await _press(t, LogicalKeyboardKey.select);
      expect(state.upNext.visible, isTrue);
      expect(engine.state.value.playing, !playing);
      await _press(t, LogicalKeyboardKey.arrowUp);
      expect(_lit(), 'up-next-play');
      await _press(t, LogicalKeyboardKey.escape);
      expect(state.upNext.visible, isFalse);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await _close(t);
    });

    testWidgets('«Back» of the system cancels too (BUG-625)', (t) async {
      final (_, state) = await card(t);
      await t.binding.handlePopRoute();
      await _wait(t);
      expect(state.upNext.visible, isFalse);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await _close(t);
    });

    testWidgets('it stays lit when the controls hide', (t) async {
      final (_, state) = await card(t);
      state.osd.hide();
      await _wait(t);
      expect(_lit(), 'up-next-play');
      await _close(t);
    });

    testWidgets('«Skip credits» is reached', (t) async {
      final (engine, state) = await _open(
        t,
        size: const Size(960, 540),
        tv: true,
        text: _narrow,
        next: true,
        segments: const [
          SkipSegment(
            kind: SkipKind.credits,
            start: Duration(seconds: 30),
            end: Duration(seconds: 90),
          ),
        ],
      );
      engine.advance(const Duration(milliseconds: 100));
      await _wait(t, 3);
      expect(_lit(), 'up-next-play');
      // First after the transport: forward, next, then it.
      await _press(t, LogicalKeyboardKey.arrowUp);
      for (var i = 0; i < 3; i++) {
        await _press(t, LogicalKeyboardKey.arrowRight);
      }
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'osd-tv-skip');
      await _press(t, LogicalKeyboardKey.select);
      expect(state.upNext.visible, isFalse);
      expect(state.request.uri, '/m/1.mkv');
      expect(
        engine.state.value.position,
        greaterThanOrEqualTo(const Duration(seconds: 90)),
      );
      await _close(t);
    });
  });

  testWidgets('«Still watching?» with a remote: Pause pauses', (t) async {
    final (engine, state) = await _open(
      t,
      size: const Size(960, 540),
      tv: true,
      text: _narrow,
    );
    engine.emit((s) => s.copyWith(playing: true));
    void ask() => state.sleepTimer
      ..stillWatchingAfter = 1
      ..autoAdvanced();
    ask();
    await _wait(t);
    expect(_lit(), 'still-watching-yes');
    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(_lit(), 'still-watching-pause');
    expect(state.sleepTimer.asking, isTrue);
    await _press(t, LogicalKeyboardKey.select);
    expect(state.sleepTimer.asking, isFalse);
    expect(engine.state.value.playing, isFalse);

    // Any other key is an answer: somebody is there.
    engine.emit((s) => s.copyWith(playing: true));
    ask();
    await _wait(t);
    await _press(t, LogicalKeyboardKey.escape);
    expect(state.sleepTimer.asking, isFalse);
    expect(engine.state.value.playing, isTrue);
    expect(find.byType(PlayerScreen), findsOneWidget);
    await _close(t);
  });

  for (final (name, size, tv) in [
    ('phone', const Size(390, 844), false),
    ('TV', const Size(960, 540), true),
  ]) {
    testWidgets('no next episode behind «Still watching?»: $name', (t) async {
      final (engine, state) = await _open(
        t,
        size: size,
        tv: tv,
        text: _narrow,
        next: true,
        segments: const [
          SkipSegment(
            kind: SkipKind.credits,
            start: Duration(seconds: 30),
            end: Duration(minutes: 30),
          ),
        ],
      );
      engine.advance(const Duration(milliseconds: 100));
      await _wait(t);
      expect(_key('up-next'), findsOneWidget);

      state.sleepTimer
        ..stillWatchingAfter = 1
        ..autoAdvanced();
      await _wait(t);
      expect(_key('still-watching'), findsOneWidget);
      expect(_key('up-next'), findsNothing);
      // Longer than the card counts, and past the end of the episode.
      await _wait(t, 120);
      engine.finish();
      await _wait(t, 120);
      expect(_opened(engine), 1);
      expect(_key('up-next'), findsNothing);

      state.sleepTimer.stillWatching();
      await _wait(t);
      expect(_key('still-watching'), findsNothing);
      expect(_key('up-next'), findsOneWidget);
      if (tv) expect(_lit(), 'up-next-play');
      await _wait(t, 120);
      expect(_opened(engine), 2);
      await _close(t);
    });
  }
}
