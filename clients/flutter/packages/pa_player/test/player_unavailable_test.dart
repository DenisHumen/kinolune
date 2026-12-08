// SPDX-License-Identifier: MPL-2.0
//
// BUG-094: without a player engine (no libmpv, e.g. iOS without
// Mpv.framework) the video player says so and lets the user go back.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

Widget _app(Widget Function() screen) => MaterialApp(
  home: Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => screen())),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

PlayerScreen _screen() => PlayerScreen(
  request: const PlayRequest(uri: '/media/sample.mkv', title: 'Sample clip'),
  onProgress: (_, _) {},
);

void main() {
  tearDown(() => debugPaPlayerInitError = null);

  testWidgets('no engine: message, title and the back button closes it', (
    t,
  ) async {
    debugPaPlayerInitError = Exception('Cannot find Mpv.framework/Mpv');
    expect(paPlayerAvailable, isFalse);
    await t.pumpWidget(_app(_screen));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();

    expect(find.text(PaPlayerStrings.en.playerUnavailable), findsOneWidget);
    expect(find.text(PaPlayerStrings.en.playerUnavailableHint), findsOneWidget);
    expect(find.text('Sample clip'), findsOneWidget);
    expect(t.takeException(), isNull);

    await t.tap(find.byKey(const ValueKey('player-unavailable-close')));
    await t.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('no engine: the app bar arrow and system back close it too', (
    t,
  ) async {
    debugPaPlayerInitError = Exception('no libmpv');
    await t.pumpWidget(_app(_screen));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('player-unavailable-back')));
    await t.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);

    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(PlayerUnavailableView), findsOneWidget);
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    await nav.maybePop();
    await t.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
  });

  testWidgets('no engine: a wrapping factory (as in the app) is caught too', (
    t,
  ) async {
    debugPaPlayerInitError = Exception('no libmpv');
    var calls = 0;
    await t.pumpWidget(
      _app(
        () => PlayerScreen(
          request: const PlayRequest(uri: '/media/sample.mkv', title: 'x'),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) {
            calls++;
            return MediaKitEngine.create(video: video);
          },
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(PlayerUnavailableView), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('no engine: public controls reached by a GlobalKey do nothing', (
    t,
  ) async {
    debugPaPlayerInitError = Exception('no libmpv');
    final key = GlobalKey<PlayerScreenState>();
    await t.pumpWidget(
      _app(
        () => PlayerScreen(
          key: key,
          request: const PlayRequest(uri: '/media/sample.mkv', title: 'x'),
          onProgress: (_, _) {},
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    final p = key.currentState!;
    expect(p.engineUnavailable, isTrue);
    // As the Twitch screens do: seek, and restore brightness and volume.
    p
      ..seekTo(const Duration(seconds: 5))
      ..seekBy(const Duration(seconds: 10))
      ..setVolume(50)
      ..setBrightness(0.5)
      ..togglePlay()
      ..resume()
      ..sleepPause()
      ..sleepFade(0.5)
      ..stillWatchingPause()
      ..stepSpeed(1)
      ..startHold()
      ..endHold()
      ..tapSeek(1)
      ..skipSegment()
      ..previousChapter()
      ..nextChapter();
    await p.retry();
    await p.enterPip();
    await p.exportStats();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byType(PlayerUnavailableView), findsOneWidget);

    p.exit();
    await t.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
  });

  testWidgets('an engine that needs no libmpv still plays without it', (
    t,
  ) async {
    debugPaPlayerInitError = Exception('no libmpv');
    final engine = FakePlayerEngine(loadedDuration: const Duration(minutes: 1));
    await t.pumpWidget(
      _app(
        () => PlayerScreen(
          request: const PlayRequest(uri: '/media/sample.mkv', title: 'x'),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(PlayerUnavailableView), findsNothing);
    expect(
      t.state<PlayerScreenState>(find.byType(PlayerScreen)).engineUnavailable,
      isFalse,
    );
    // Leave the screen so its timers stop.
    await t.pageBack();
    await t.pumpAndSettle();
  });

  test('MediaKitEngine fails fast with PlayerEngineUnavailable', () {
    final cause = Exception('Cannot find Mpv.framework/Mpv');
    debugPaPlayerInitError = cause;
    expect(
      () => MediaKitEngine.create(),
      throwsA(
        isA<PlayerEngineUnavailable>().having((e) => e.cause, 'cause', cause),
      ),
    );
  });
}
