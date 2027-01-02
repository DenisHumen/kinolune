// SPDX-License-Identifier: MPL-2.0
//
// BUG-084: an anime's opening and ending in the player — «Пропустить
// опенинг», «Пропустить эндинг», and «Следующая серия» on the ending — on a
// phone, a computer and a TV; segments found while the episode plays show
// up without reopening it.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/video/osd_overlays.dart' show skipLabel;
import 'package:pa_player/testing.dart';

const _opening = SkipSegment(
  kind: SkipKind.intro,
  start: Duration(seconds: 62),
  end: Duration(seconds: 151),
  anime: true,
);

/// The ending, then a 30-second preview of the next episode.
const _ending = SkipSegment(
  kind: SkipKind.credits,
  start: Duration(minutes: 21, seconds: 50),
  end: Duration(minutes: 23, seconds: 20),
  anime: true,
);

const _length = Duration(minutes: 23, seconds: 50);

/// Screens the player runs on.
enum _Device {
  phone(Size(720, 1480), 2),
  computer(Size(1440, 900), 1),
  tv(Size(1920, 1080), 1);

  const _Device(this.size, this.ratio);
  final Size size;
  final double ratio;
}

class _Harness {
  final engine = FakePlayerEngine(loadedDuration: _length);
  Future<UpNextItem?> Function()? loadNext;

  /// The positions episode 3 reported (BUG-112).
  final reported = <int>[];

  Widget screen(PlayRequest request, {Duration? refresh, bool tv = false}) =>
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: PaPlayerStrings.supportedLocales,
        localizationsDelegates: const [
          PaPlayerStrings.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: PlayerScreen(
          request: request,
          onProgress: (position, _) => reported.add(position),
          engineFactory: ({bool video = true}) => engine,
          loadNext: loadNext,
          tvLayout: tv,
          skipSegmentsRefresh: refresh ?? const Duration(seconds: 15),
        ),
      );

  Future<void> open(
    WidgetTester t,
    _Device device, {
    List<SkipSegment> segments = const [_opening, _ending],
    int startMs = 0,
    bool tvLayout = false,
  }) async {
    t.view.physicalSize = device.size;
    t.view.devicePixelRatio = device.ratio;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      screen(
        PlayRequest(
          uri: '/a/e3.mkv',
          title: 'Серия 3',
          startPositionMs: startMs,
          skipSegments: segments,
        ),
        tv: tvLayout,
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
  }

  List<String> get seeks =>
      engine.calls.where((c) => c.startsWith('seek:')).toList();
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

UpNextItem _next() => UpNextItem(
  request: const PlayRequest(uri: '/a/e4.mkv', title: 'Серия 4'),
  onProgress: (_, _) {},
);

void main() {
  test('labels: an anime says opening and ending', () {
    const l = PaPlayerStrings.ru;
    expect(skipLabel(SkipKind.intro, l), 'Пропустить заставку');
    expect(skipLabel(SkipKind.intro, l, anime: true), 'Пропустить опенинг');
    expect(skipLabel(SkipKind.credits, l, anime: true), 'Пропустить эндинг');
    expect(skipLabel(SkipKind.recap, l, anime: true), 'Пропустить пересказ');
    expect(
      skipLabel(SkipKind.intro, PaPlayerStrings.en, anime: true),
      'Skip Opening',
    );
    expect(
      skipLabel(SkipKind.credits, PaPlayerStrings.uk, anime: true),
      'Пропустити ендінг',
    );
  });

  group('DSN-068: the offer of a TV', () {
    final offer = find.byKey(const ValueKey('osd-skip-segment'));

    /// At the opening with the panel gone.
    Future<_Harness> clean(WidgetTester t) async {
      final h = _Harness();
      await h.open(t, _Device.tv, startMs: 70000, tvLayout: true);
      expect(offer, findsNothing, reason: 'one layer at a time');
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(milliseconds: 600));
      expect(offer, findsOneWidget);
      expect(find.text('OK'), findsOneWidget);
      return h;
    }

    testWidgets('«OK» takes it', (t) async {
      final h = await clean(t);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      expect(h.seeks.last, 'seek:151000');
      expect(offer, findsNothing);
      await _close(t);
    });

    testWidgets('after six seconds «OK» pauses, the panel still skips', (
      t,
    ) async {
      final h = await clean(t);
      await t.pump(const Duration(seconds: 6));
      await t.pump();
      expect(offer, findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump(const Duration(milliseconds: 600));
      expect(h.engine.calls, contains('pause'));
      expect(h.seeks, isNot(contains('seek:151000')));
      // Right of the transport: «Skip» first.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      for (var i = 0; i < 2; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await t.pump();
      }
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      expect(h.seeks.last, 'seek:151000');
      await _close(t);
    });

    testWidgets('«Back» puts away the offer alone', (t) async {
      final h = await clean(t);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(offer, findsNothing);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      expect(h.engine.calls, contains('pause'));
      await _close(t);
    });
  });

  for (final device in _Device.values) {
    testWidgets('${device.name}: «Пропустить опенинг» skips the opening', (
      t,
    ) async {
      final h = _Harness();
      await h.open(t, device, startMs: 70000);
      expect(find.text('Пропустить опенинг'), findsOneWidget);
      if (device == _Device.tv) {
        // The remote: OK with the controls hidden skips.
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await t.tap(find.byKey(const ValueKey('osd-skip-segment')));
      }
      await t.pump();
      expect(h.seeks.last, 'seek:151000');
      expect(find.text('Пропустить опенинг'), findsNothing);
      await _close(t);
    });

    testWidgets('BUG-288: ${device.name}: nothing stands on the bar', (
      t,
    ) async {
      final h = _Harness()..loadNext = () async => _next();
      await h.open(t, device, startMs: 70000, tvLayout: device == _Device.tv);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp); // brings the bar
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      final bar = find.byKey(const ValueKey('osd-bar'));
      final skip = find.byKey(const ValueKey('osd-skip-segment'));
      if (device == _Device.tv) {
        // DSN-068: the panel of a TV has «Skip» of its own.
        expect(skip, findsNothing);
        expect(find.byKey(const ValueKey('osd-skip-now')), findsOneWidget);
      } else {
        expect(t.getRect(skip).bottom, lessThan(t.getRect(bar).top));
      }
      await h.engine.seek(const Duration(minutes: 21, seconds: 55));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      final card = t.getRect(find.byKey(const ValueKey('up-next')));
      expect(card.bottom, lessThan(t.getRect(bar).top));
      expect(card.top, greaterThan(0));
      await _close(t);
    });

    testWidgets('${device.name}: the ending offers «Следующая серия» and '
        '«Пропустить эндинг»', (t) async {
      final h = _Harness()..loadNext = () async => _next();
      await h.open(t, device);
      await h.engine.seek(const Duration(minutes: 21, seconds: 55));
      await t.pump();
      expect(find.byKey(const ValueKey('up-next')), findsOneWidget);
      expect(find.text('Серия 4'), findsOneWidget);
      expect(find.text('Следующая серия'), findsOneWidget);
      // The preview follows the ending: skipping only the ending is offered.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('up-next-skip-credits')),
          matching: find.text('Пропустить эндинг'),
        ),
        findsOneWidget,
      );
      await t.tap(find.byKey(const ValueKey('up-next-skip-credits')));
      await t.pump();
      expect(h.seeks.last, 'seek:${_ending.end.inMilliseconds}');
      expect(find.byKey(const ValueKey('up-next')), findsNothing);
      expect(h.engine.uris.last, '/a/e3.mkv');

      // Back into the ending: «Следующая серия» plays episode 4.
      await h.engine.seek(const Duration(minutes: 22));
      await t.pump();
      expect(find.text('Следующая серия'), findsOneWidget);
      if (device == _Device.tv) {
        await t.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await t.tap(find.byKey(const ValueKey('up-next-play')));
      }
      await t.pump();
      expect(h.engine.uris.last, '/a/e4.mkv');
      await _close(t);
    });
  }

  testWidgets('BUG-112: leaving from the ending marks the episode watched', (
    t,
  ) async {
    final h = _Harness()..loadNext = () async => _next();
    await h.open(t, _Device.computer);
    // Before the ending, «Следующая серия» is not offered and nothing is
    // reported as the end.
    await h.engine.seek(const Duration(minutes: 10));
    await t.pump();
    expect(h.reported, isNot(contains(_length.inMilliseconds)));
    // In the ending (below the 90 % threshold): on to episode 4.
    await h.engine.seek(const Duration(minutes: 21, seconds: 55));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('up-next-play')));
    await t.pump();
    expect(h.engine.uris.last, '/a/e4.mkv');
    // The last word: a place in the ending would be where it opens next time.
    expect(h.reported.last, _length.inMilliseconds);
    await _close(t);
  });

  testWidgets('BUG-112: «Пропустить эндинг» marks the episode watched', (
    t,
  ) async {
    final h = _Harness()..loadNext = () async => _next();
    await h.open(t, _Device.phone);
    await h.engine.seek(const Duration(minutes: 21, seconds: 55));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('up-next-skip-credits')));
    await t.pump();
    expect(h.reported, contains(_length.inMilliseconds));
    await _close(t);
  });

  testWidgets('the last episode: «Пропустить эндинг» without a card', (
    t,
  ) async {
    final h = _Harness();
    await h.open(t, _Device.computer);
    await h.engine.seek(const Duration(minutes: 22));
    await t.pump();
    expect(find.byKey(const ValueKey('up-next')), findsNothing);
    expect(find.text('Пропустить эндинг'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('osd-skip-segment')));
    await t.pump();
    expect(h.seeks.last, 'seek:${_ending.end.inMilliseconds}');
    await _close(t);
  });

  testWidgets('credits up to the end: the card says «Следующая серия» and '
      'has nothing to skip to', (t) async {
    final h = _Harness()..loadNext = () async => _next();
    await h.open(
      t,
      _Device.computer,
      segments: const [
        SkipSegment(
          kind: SkipKind.credits,
          start: Duration(minutes: 22, seconds: 20),
          end: _length,
          anime: true,
        ),
      ],
    );
    await h.engine.seek(const Duration(minutes: 22, seconds: 30));
    await t.pump();
    expect(find.text('Следующая серия'), findsOneWidget);
    expect(find.byKey(const ValueKey('up-next-skip-credits')), findsNothing);
    await _close(t);
  });

  testWidgets('segments found while the episode plays show up', (t) async {
    final h = _Harness();
    var calls = 0;
    Future<List<SkipSegment>> refresh() async {
      calls++;
      // The season's first files are read after a while.
      return calls < 7 ? const [] : const [_opening, _ending];
    }

    t.view.physicalSize = _Device.computer.size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      h.screen(
        PlayRequest(
          uri: '/a/e1.mkv',
          title: 'Серия 1',
          startPositionMs: 60000,
          refreshSkipSegments: refresh,
        ),
        refresh: const Duration(seconds: 5),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    await h.engine.seek(const Duration(seconds: 65));
    await t.pump();
    expect(find.byKey(const ValueKey('osd-skip-segment')), findsNothing);
    // Five times in the first round (BUG-339), then once a round.
    await t.pump(const Duration(seconds: 5));
    expect(calls, 5);
    await t.pump(const Duration(seconds: 5));
    expect(find.byKey(const ValueKey('osd-skip-segment')), findsNothing);
    await t.pump(const Duration(seconds: 5));
    await t.pump();
    expect(calls, 7);
    expect(find.text('Пропустить опенинг'), findsOneWidget);
    // The same three times more: the player stops asking.
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 30));
    expect(calls, 10);
    await _close(t);
  });

  testWidgets('the opening of a new episode is there in seconds, the ending '
      'the season gives later too (BUG-339)', (t) async {
    final h = _Harness();
    var calls = 0;
    t.view.physicalSize = _Device.computer.size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      h.screen(
        PlayRequest(
          uri: '/a/e1.mkv',
          title: 'Серия 1',
          startPositionMs: 65000,
          refreshSkipSegments: () async {
            calls++;
            return calls < 7 ? const [_opening] : const [_opening, _ending];
          },
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    await h.engine.seek(const Duration(seconds: 65));
    await t.pump(const Duration(seconds: 3));
    await t.pump();
    expect(calls, 1);
    expect(find.text('Пропустить опенинг'), findsOneWidget);
    // The same opening again and again does not end the questions early.
    for (final s in [3, 3, 3, 3, 15, 15]) {
      await t.pump(Duration(seconds: s));
    }
    expect(calls, 7);
    await h.engine.seek(const Duration(minutes: 22, seconds: 30));
    await t.pump();
    expect(find.text('Пропустить эндинг'), findsOneWidget);
    await _close(t);
  });

  testWidgets('no refresh with skipping off', (t) async {
    var calls = 0;
    final engine = FakePlayerEngine(loadedDuration: _length);
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: PlayRequest(
            uri: '/a/e1.mkv',
            title: 'E1',
            refreshSkipSegments: () async {
              calls++;
              return const [_opening];
            },
          ),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
          skipMode: SkipMode.off,
          skipSegmentsRefresh: const Duration(seconds: 1),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 5));
    expect(calls, 0);
    await _close(t);
  });
}
