// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/display');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  String? answer;

  setUp(() {
    calls = [];
    answer = '3840x2160@23.976';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'match' ? answer : null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  DisplayMatcher matcher([
    DisplayMatchSettings settings = const DisplayMatchSettings(),
  ]) => DisplayMatcher(settings: settings, channel: channel, enabled: true);

  FakePlayerEngine engineOf(DisplayMatcher m, {bool video = true}) =>
      m.wrap(({bool video = true}) => FakePlayerEngine())(video: video)
          as FakePlayerEngine;

  void playVideo(
    FakePlayerEngine e,
    double fps, {
    int w = 3840,
    int h = 2160,
  }) => e.emit(
    (s) => s.copyWith(
      videoTrack: MediaTrack(id: '1', width: w, height: h, fps: fps),
      videoWidth: w,
      videoHeight: h,
    ),
  );

  group('DisplayMatchSettings', () {
    test('defaults: frame rate on, resolution kept, Dolby Vision native', () {
      const s = DisplayMatchSettings();
      expect(s.frameRate, FrameRateMatch.auto);
      expect(s.resolution, isFalse);
      expect(s.dynamicRange, isTrue);
      expect(DisplayMatchSettings.fromJson(null), s);
      expect(DisplayMatchSettings.fromJson(const {}), s);
    });

    test('round-trips through the map the Android side reads', () {
      const s = DisplayMatchSettings(
        frameRate: FrameRateMatch.off,
        resolution: true,
        dynamicRange: false,
      );
      expect(s.toJson(), {
        'frame_rate': 'off',
        'resolution': true,
        'dynamic_range': false,
      });
      expect(DisplayMatchSettings.fromJson(s.toJson()), s);
      expect(
        s.copyWith(frameRate: FrameRateMatch.auto).frameRate,
        FrameRateMatch.auto,
      );
    });
  });

  group('DisplayMatcher', () {
    test('switches once the frame rate is known, then restores', () async {
      final m = matcher();
      final e = engineOf(m);
      e.emit((s) => s.copyWith(position: const Duration(seconds: 1)));
      await pumpEventQueue();
      expect(calls, isEmpty, reason: 'no video track yet');

      playVideo(e, 23.976);
      await pumpEventQueue();
      expect(calls.single.method, 'match');
      expect(calls.single.arguments, {
        'fps': 23.976,
        'width': 3840,
        'height': 2160,
        'options': const DisplayMatchSettings().toJson(),
      });
      expect(m.mode.value, '3840x2160@23.976');

      // Position ticks of the same video do not switch again.
      e.emit((s) => s.copyWith(position: const Duration(seconds: 2)));
      await pumpEventQueue();
      expect(calls, hasLength(1));

      // The next episode at 25 fps switches again.
      playVideo(e, 25, w: 1920, h: 1080);
      await pumpEventQueue();
      expect(calls.last.method, 'match');
      expect((calls.last.arguments as Map)['fps'], 25.0);
      expect((calls.last.arguments as Map)['width'], 1920);

      await m.restore();
      expect(calls.last.method, 'restore');
      expect(m.mode.value, isNull);
    });

    test('the track libmpv picks by itself counts', () async {
      final m = matcher();
      engineOf(m).emit(
        (s) => s.copyWith(
          videoTracks: const [
            MediaTrack(id: '1', width: 1920, height: 1080, fps: 25),
            MediaTrack(
              id: '2',
              width: 1920,
              height: 1080,
              fps: 24,
              isDefault: true,
            ),
          ],
        ),
      );
      await pumpEventQueue();
      expect((calls.single.arguments as Map)['fps'], 24.0);
      await m.restore();
    });

    test('nothing to restore when the display was not touched', () async {
      answer = null;
      final m = matcher();
      playVideo(engineOf(m), 60);
      await pumpEventQueue();
      expect(calls.single.method, 'match');
      await m.restore();
      expect(calls, hasLength(1));
    });

    test('«Частота кадров: Выкл» never touches the display', () async {
      final m = matcher(
        const DisplayMatchSettings(frameRate: FrameRateMatch.off),
      );
      expect(m.enabled, isFalse);
      playVideo(engineOf(m), 24);
      await pumpEventQueue();
      await m.restore();
      expect(calls, isEmpty);
    });

    test('audio engines are left alone', () async {
      final m = matcher();
      playVideo(engineOf(m, video: false), 24);
      await pumpEventQueue();
      expect(calls, isEmpty);
    });

    test('refresh rate of a mode', () {
      expect(DisplayMatcher.refreshRateOf('3840x2160@23.976'), 23.976);
      expect(DisplayMatcher.refreshRateOf('1920x1080@50.000'), 50);
      expect(DisplayMatcher.refreshRateOf('nonsense'), isNull);
    });
  });

  group('RefreshRates', () {
    test('hertz of Windows are whole, of Linux exact', () {
      expect(RefreshRates.hzOf(59.0), 59);
      expect(RefreshRates.hzOf(143.97), 143.97);
      expect(RefreshRates.hzOf(23), closeTo(23.976, .001));
      expect(RefreshRates.hzOf(59), closeTo(59.94, .001));
      expect(RefreshRates.hzOf(119), closeTo(119.88, .001));
      expect(RefreshRates.hzOf(24), 24);
      expect(RefreshRates.hzOf(144), 144);
      expect(RefreshRates.hzOf(165), 165);
    });

    test('the rate a video plays best at', () {
      const tv = [23, 24, 25, 29, 30, 50, 59, 60];
      expect(RefreshRates.choose(tv, 60, 23.976), 23);
      expect(RefreshRates.choose(tv, 60, 24), 24);
      expect(RefreshRates.choose(tv, 60, 25), 25);
      expect(RefreshRates.choose(tv, 60, 24.900398), 25);
      expect(RefreshRates.choose(tv, 60, 29.97), 29);
      expect(RefreshRates.choose(tv, 60, 30), 60, reason: 'fits already');

      // A monitor for games: no film rate, a multiple of it.
      const monitor = [50, 60, 100, 120, 144, 165, 180];
      expect(RefreshRates.choose(monitor, 180, 23.976), 120);
      expect(RefreshRates.choose(monitor, 144, 23.976), 144);
      expect(RefreshRates.choose(monitor, 180, 25), 50);
      expect(RefreshRates.choose(monitor, 180, 60), 180);

      // Linux: xrandr cuts to two digits, monitors are a little off.
      const linux = [23.98, 24.0, 50.0, 59.94, 60.0, 143.97];
      expect(RefreshRates.choose(linux, 60.0, 23.976), 23.98);
      expect(RefreshRates.choose(linux, 60.0, 24), 24);
      expect(RefreshRates.choose(linux, 143.97, 29.97), 59.94);

      expect(RefreshRates.choose(const [60], 60, 24), isNull);
      expect(RefreshRates.choose(const [60], 60, 0), isNull);
      expect(RefreshRates.choose(const [60], 60, double.nan), isNull);
    });
  });

  group('WindowDisplayMatcher', () {
    late bool fullscreen;
    late int rate;
    late int own;
    late List<int> rates;
    late bool allowed;

    setUp(() {
      fullscreen = false;
      rate = own = 180;
      rates = [50, 60, 120, 144, 180];
      allowed = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'state':
            return {
              'fullscreen': fullscreen,
              'width': 3440,
              'height': 1440,
              'rate': rate,
              'rates': rates,
            };
          case 'set':
            if (allowed) rate = (call.arguments as Map)['rate'] as int;
            return allowed;
          case 'restore':
            rate = own;
        }
        return null;
      });
    });

    WindowDisplayMatcher window({bool enabled = true}) => WindowDisplayMatcher(
      settings: const DisplayMatchSettings(),
      channel: channel,
      enabled: enabled,
      settle: Duration.zero,
    );

    Future<void> resized(WindowDisplayMatcher m) async {
      m.didChangeMetrics();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await pumpEventQueue();
    }

    Iterable<String> changes() =>
        calls.map((c) => c.method).where((m) => m != 'state');

    test('only while the window fills the monitor', () async {
      final m = window();
      playVideo(engineOf(m), 23.976);
      await pumpEventQueue();
      expect(changes(), isEmpty);
      expect(m.mode.value, isNull);

      fullscreen = true;
      await resized(m);
      expect(rate, 120);
      expect(m.mode.value, '3440x1440@120.000');
      await resized(m);
      expect(changes(), ['set'], reason: 'nothing new to do');

      fullscreen = false;
      await resized(m);
      expect(rate, 180);
      expect(m.mode.value, isNull);
      expect(changes(), ['set', 'restore']);
      await m.restore();
      expect(changes(), ['set', 'restore']);
    });

    test('the next video has its own rate; closing puts it back', () async {
      fullscreen = true;
      final m = window();
      final e = engineOf(m);
      playVideo(e, 24);
      await pumpEventQueue();
      expect(rate, 120);
      playVideo(e, 25);
      await pumpEventQueue();
      expect(rate, 50);
      await m.restore();
      expect(rate, 180);
      expect(changes(), ['set', 'set', 'restore']);
      await resized(m);
      expect(rate, 180, reason: 'closed');
    });

    test(
      'no mode fits the next video: the monitor goes back (BUG-233)',
      () async {
        fullscreen = true;
        rates = [24, 60];
        rate = own = 60;
        final m = window();
        final e = engineOf(m);
        playVideo(e, 24);
        await pumpEventQueue();
        expect(rate, 24);
        playVideo(e, 25);
        await pumpEventQueue();
        expect(changes(), ['set', 'restore']);
        expect(rate, 60);
        expect(m.mode.value, isNull);
        await m.restore();
        expect(changes(), ['set', 'restore']);
      },
    );

    test('closed while the monitor changes: put back after it', () async {
      fullscreen = true;
      final m = window();
      playVideo(engineOf(m), 24);
      await m.restore();
      await pumpEventQueue();
      expect(rate, 180);
    });

    test('a fitting rate, a refusal and the switch off', () async {
      fullscreen = true;
      final fits = window();
      playVideo(engineOf(fits), 60);
      await pumpEventQueue();
      expect(fits.mode.value, '3440x1440@180.000');
      await fits.restore();
      expect(changes(), isEmpty);

      allowed = false;
      final refused = window();
      playVideo(engineOf(refused), 24);
      await pumpEventQueue();
      expect(refused.mode.value, isNull);
      await refused.restore();
      expect(changes(), ['set']);

      calls.clear();
      final off = window(enabled: false);
      playVideo(engineOf(off), 24);
      await resized(off);
      await off.restore();
      expect(calls, isEmpty);
    });
  });
}
