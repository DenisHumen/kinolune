// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: settings, rules, the sound and the motor together, on fakes.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';

class _Jumps extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// A film with a loud bass everywhere, measured 200 ms ahead.
class _Film implements FilmSoundSource {
  _Film(this.now);

  final double Function() now;

  @override
  final _Jumps jumps = _Jumps();

  bool willing = true;
  int starts = 0;
  int stops = 0;
  bool running = false;
  double rate = 1;

  /// The engine takes its time to stop.
  Completer<void>? slowStop;

  /// The engine is gone and says so with an error.
  bool gone = false;

  /// The place of the film at [_at].
  double _place = 0;
  double _at = 0;
  double _measured = 0;

  double get place => running ? _place + (now() - _at) * rate : _place;

  void run() {
    _at = now();
    running = true;
  }

  void pause() {
    _place = place;
    running = false;
  }

  void seek(double to) {
    _place = to;
    _at = now();
    _measured = to;
    jumps.fire();
  }

  @override
  Future<bool> start() async {
    starts++;
    _measured = place;
    return willing;
  }

  @override
  Future<void> stop() async {
    stops++;
    await slowStop?.future;
  }

  @override
  Future<double?> heard() async => gone ? throw StateError('gone') : place;

  @override
  List<SoundWindow> read() {
    final out = <SoundWindow>[];
    while (_measured < place + 0.2) {
      _measured += 0.012;
      out.add(SoundWindow(time: _measured, duration: 0.012, full: -8, low: -8));
    }
    return out;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The backend's clock is this far from the app's.
  const shift = 1000.0;

  late double Function() now;
  late FakeFilmHapticsBackend fake;
  late FilmHaptics service;
  late Haptics haptics;
  late _Film film;
  FilmHapticsSession? session;

  Future<void> begin(WidgetTester tester) async {
    final from = tester.binding.clock.now();
    now = () =>
        tester.binding.clock.now().difference(from).inMicroseconds / 1e6;
    fake = FakeFilmHapticsBackend(clock: () => now() + shift);
    haptics = Haptics(backend: FakeHapticsBackend())..supported = true;
    service = FilmHaptics(backend: fake, haptics: haptics)
      ..enabled.value = true;
    await service.detect();
    film = _Film(now);
    session = FilmHapticsSession(source: film, service: service, clock: now);
  }

  void play({double rate = 1, bool pictureInPicture = false}) {
    film
      ..rate = rate
      ..run();
    session!.update(
      playing: true,
      rate: rate,
      foreground: true,
      pictureInPicture: pictureInPicture,
    );
  }

  void pause() {
    film.pause();
    session!.update(
      playing: false,
      rate: 1,
      foreground: true,
      pictureInPicture: false,
    );
  }

  Future<void> run(WidgetTester tester, int ms) async {
    for (var i = 0; i < ms; i += 10) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> end(WidgetTester tester) async {
    await session!.dispose();
    await tester.pump();
  }

  testWidgets('plays ahead of the sound on the clock of the backend', (
    tester,
  ) async {
    await begin(tester);
    play();
    await run(tester, 500);
    expect(session!.block, isNull);
    expect(session!.measuring, isTrue);
    expect(fake.starts, 1);
    expect(fake.batches, isNotEmpty);
    final points = [for (final b in fake.batches) ...b.points];
    expect(points.last.time, inInclusiveRange(shift + 0.5, shift + 0.62));
    expect(points.last.intensity, greaterThan(0.3));
    await end(tester);
    expect(film.stops, 1);
    expect(fake.stops, 1);
    expect(fake.watcher, isNull);
  });

  testWidgets('switched off: the engine measures nothing', (tester) async {
    await begin(tester);
    service.enabled.value = false;
    play();
    await run(tester, 200);
    expect(film.starts, 0);
    expect(fake.watcher, isNull);
    expect(session!.block, FilmHapticsBlock.off);

    service.enabled.value = true;
    await run(tester, 200);
    expect(film.starts, 1);
    // The general switch turns it off too.
    haptics.enabled.value = false;
    await run(tester, 50);
    expect(film.stops, 1);
    expect(session!.block, FilmHapticsBlock.off);
    await end(tester);
  });

  testWidgets('headphones stop it, the speaker brings it back', (tester) async {
    await begin(tester);
    play();
    await run(tester, 200);
    fake.surround(
      const FilmHapticsSurroundings(routes: {SoundRoute.headphones}),
    );
    await run(tester, 50);
    expect(film.stops, 1);
    final before = fake.batches.length;
    await run(tester, 300);
    expect(fake.batches, hasLength(before));
    fake.surround(const FilmHapticsSurroundings());
    await run(tester, 300);
    expect(film.starts, 2);
    expect(fake.batches.length, greaterThan(before));
    await end(tester);
  });

  testWidgets('a phone put on the table is left alone', (tester) async {
    await begin(tester);
    play();
    await run(tester, 100);
    for (var i = 0; i < 9; i++) {
      fake.watcher!.onHold(
        const HoldSample(seconds: 1, tilt: 0.01, faceDown: false),
      );
    }
    await run(tester, 50);
    expect(session!.block, FilmHapticsBlock.notInHand);
    expect(fake.stops, 1);
    expect(film.stops, 0, reason: 'the sound chain stays as it is');
    final before = fake.batches.length;
    await run(tester, 300);
    expect(fake.batches, hasLength(before));
    fake.watcher!.onHold(
      const HoldSample(seconds: 1, tilt: 3, faceDown: false),
    );
    await run(tester, 200);
    expect(session!.block, isNull);
    expect(fake.starts, 2);
    expect(fake.batches.length, greaterThan(before));
    await end(tester);
  });

  testWidgets('pause silences at once and does not measure anew', (
    tester,
  ) async {
    await begin(tester);
    play();
    await run(tester, 300);
    final flushes = fake.flushes;
    pause();
    await tester.pump();
    expect(fake.flushes, flushes + 1);
    final before = fake.batches.length;
    await run(tester, 1000);
    expect(fake.batches, hasLength(before));
    expect(film.stops, 0);
    play();
    await run(tester, 200);
    expect(film.starts, 1);
    expect(fake.batches.length, greaterThan(before));
    await end(tester);
  });

  testWidgets('a seek silences and goes on at the new place', (tester) async {
    await begin(tester);
    play();
    await run(tester, 300);
    final flushes = fake.flushes;
    film.seek(600);
    await tester.pump();
    expect(fake.flushes, flushes + 1);
    fake.batches.clear();
    await run(tester, 200);
    final last = fake.batches.last.points.last.time;
    expect(last, inInclusiveRange(shift + 0.5, shift + 0.65));
    await end(tester);
  });

  testWidgets('strength 0 is off, picture in picture too', (tester) async {
    await begin(tester);
    service.strength.value = 0;
    play();
    await run(tester, 100);
    expect(film.starts, 0);
    service.strength.value = 1;
    play(pictureInPicture: true);
    await run(tester, 100);
    expect(film.starts, 0);
    expect(session!.block, FilmHapticsBlock.pictureInPicture);
    await end(tester);
  });

  testWidgets('an engine that cannot measure is asked once', (tester) async {
    await begin(tester);
    film.willing = false;
    play();
    await run(tester, 100);
    pause();
    play();
    await run(tester, 100);
    expect(film.starts, 1);
    expect(fake.batches, isEmpty);
    await end(tester);
  });

  testWidgets('the motor is let go before the engine is done', (tester) async {
    await begin(tester);
    play();
    await run(tester, 200);
    film.slowStop = Completer<void>();
    final done = session!.dispose();
    await tester.pump();
    expect(film.stops, 1);
    expect(fake.stops, 1, reason: 'the next player may have it by now');
    film.slowStop!.complete();
    await done;
    expect(fake.stops, 1);
  });

  testWidgets('a clock that fails is no error of the app', (tester) async {
    await begin(tester);
    film.gone = true;
    play();
    await run(tester, 200);
    expect(tester.takeException(), isNull);
    expect(fake.batches, isEmpty);
    await end(tester);
  });

  test('detect: only a phone that can', () async {
    Future<bool> detect({required bool phone, required bool motor}) async {
      final s = FilmHaptics(
        backend: FakeFilmHapticsBackend(isSupported: motor),
        haptics: Haptics(backend: FakeHapticsBackend())..supported = phone,
      );
      await s.detect();
      return s.supported.value;
    }

    expect(await detect(phone: true, motor: true), isTrue);
    expect(await detect(phone: true, motor: false), isFalse);
    expect(await detect(phone: false, motor: true), isFalse);
  });

  test('the preview follows the strength and the switch', () async {
    final backend = FakeFilmHapticsBackend(clock: () => 7);
    final s = FilmHaptics(
      backend: backend,
      haptics: Haptics(backend: FakeHapticsBackend())..supported = true,
    )..strength.value = 0.5;
    await s.detect();
    await s.preview();
    expect(backend.batches, isEmpty);
    s.enabled.value = true;
    await s.preview();
    final batch = backend.batches.single;
    expect(batch.hits.single.intensity, 0.5);
    expect(batch.points.first.time, greaterThan(7));
    expect(batch.ends, isTrue);
  });

  test('the channel: what goes out and what comes in', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannelFilmHapticsBackend.channel;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'supported' ? true : null;
    });
    final backend = MethodChannelFilmHapticsBackend();
    expect(await backend.supported(), isTrue);
    await backend.play(
      const HapticBatch(points: [HapticPoint(1.5, 0.5, 0.25)], ends: true),
    );
    final args = calls.last.arguments as Map;
    expect(args['points'], Float64List.fromList([1.5, 0.5, 0.25]));
    expect(args['hits'], isEmpty);
    expect(args['ends'], isTrue);

    FilmHapticsSurroundings? around;
    HoldSample? hold;
    await backend.watch(
      FilmHapticsWatcher(
        onSurroundings: (s) => around = s,
        onHold: (h) => hold = h,
      ),
    );
    expect(calls.last.arguments, {'on': true});
    Future<void> send(String method, Object args) =>
        messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
    await send('surroundings', {
      'routes': ['headphones'],
      'battery': 0.4,
    });
    await send('hold', {'seconds': 1.0, 'tilt': 0.3, 'faceDown': true});
    expect(around!.routes, {SoundRoute.headphones});
    expect(hold!.faceDown, isTrue);

    messenger.setMockMethodCallHandler(channel, null);
    expect(await backend.supported(), isFalse, reason: 'no native part');
  });
}
