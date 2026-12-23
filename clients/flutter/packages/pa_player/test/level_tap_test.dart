// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the filter that measures the sound, what it prints, and the
// player screen that hands it to the vibration.
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

class _Pipe implements LevelPipe {
  _Pipe(this.log);

  final List<String> log;
  List<Uint8List> arrived = [];

  @override
  int get writeEnd => 7;

  @override
  List<Uint8List> take() {
    final all = arrived;
    arrived = [];
    return all;
  }

  @override
  void close() => log.add('close');
}

class _Source implements FilmSoundSource {
  int starts = 0;
  int stops = 0;

  @override
  final ChangeNotifier jumps = ChangeNotifier();

  @override
  Future<bool> start() async {
    starts++;
    return true;
  }

  @override
  Future<void> stop() async => stops++;

  @override
  Future<double?> heard() async => 0;

  @override
  List<SoundWindow> read() => const [];
}

Uint8List _bytes(String s) => Uint8List.fromList(s.codeUnits);

void main() {
  group('LevelFilter', () {
    test('mpv reads exactly the graph', () {
      final f = LevelFilter.build(42);
      final m = RegExp(r'^lavfi=%(\d+)%').firstMatch(f)!;
      final graph = f.substring(m.end);
      expect(graph, hasLength(int.parse(m.group(1)!)));
      expect(graph, contains(r'file=pipe\\:42,'));
      expect(graph, startsWith('asplit[a][b];'));
      expect(graph, endsWith('[a]anull'));
    });

    test('the measuring comes first, the speed last', () {
      expect(LevelFilter.chain(), '');
      expect(LevelFilter.chain(speed: true), 'scaletempo2');
      expect(
        LevelFilter.chain(tap: 'tap', processing: 'boost', speed: true),
        'tap,boost,scaletempo2',
      );
      expect(LevelFilter.chain(tap: 'tap'), 'tap');
    });
  });

  group('LevelParser', () {
    const text =
        'frame:0    pts:0       pts_time:0\n'
        'lavfi.astats.1.RMS_level=-20.500000\n'
        'lavfi.astats.2.RMS_level=-inf\n'
        'frame:1    pts:57600192 pts_time:3600.01\n'
        'lavfi.astats.1.RMS_level=nan\n'
        'lavfi.astats.2.RMS_level=-31.25\n';

    void check(List<SoundWindow> w) {
      expect(w, hasLength(2));
      expect(w[0].time, closeTo(0.006, 1e-9));
      expect(w[0].duration, closeTo(0.012, 1e-9));
      expect(w[0].full, -20.5);
      expect(w[0].low, SoundWindow.silence);
      expect(w[1].time, closeTo(3600.018, 1e-9), reason: 'exact, from pts');
      expect(w[1].full, SoundWindow.silence);
      expect(w[1].low, -31.25);
    }

    test(
      'levels and exact times',
      () => check(LevelParser().add(_bytes(text))),
    );

    test('lines cut anywhere', () {
      final p = LevelParser();
      check([for (final c in text.split('')) ...p.add(_bytes(c))]);
    });

    test('a frame without a time is left out', () {
      expect(
        LevelParser().add(
          _bytes(
            'frame:0    pts:NOPTS   pts_time:NOPTS\n'
            'lavfi.astats.1.RMS_level=-20\n'
            'lavfi.astats.2.RMS_level=-20\n',
          ),
        ),
        isEmpty,
      );
    });
  });

  group('MpvLevelTap', () {
    test('the filter goes before the pipe', () async {
      final log = <String>[];
      final pipe = _Pipe(log);
      final tap = MpvLevelTap(
        setTap: (f) async {
          log.add(f == null ? 'out' : 'in');
          return true;
        },
        audioPts: () async => 12.5,
        openPipe: () async => pipe,
      );
      expect(tap.read(), isEmpty);
      expect(await tap.start(), isTrue);
      expect(await tap.start(), isTrue, reason: 'already on');
      pipe.arrived = [
        _bytes('frame:0    pts:0       pts_time:0\n'),
        _bytes('lavfi.astats.1.RMS_level=-9\nlavfi.astats.2.RMS_level=-9\n'),
      ];
      expect(tap.read(), hasLength(1));
      expect(await tap.heard(), 12.5);
      await tap.stop();
      await tap.stop();
      expect(log, ['in', 'out', 'close']);
      expect(tap.read(), isEmpty);
    });

    test('refused by the engine: the pipe is closed', () async {
      final log = <String>[];
      final tap = MpvLevelTap(
        setTap: (_) async => false,
        audioPts: () async => null,
        openPipe: () async => _Pipe(log),
      );
      expect(await tap.start(), isFalse);
      expect(log, ['close']);
    });

    test('a jump is told', () {
      var jumps = 0;
      final tap = MpvLevelTap(
        setTap: (_) async => true,
        audioPts: () async => null,
      );
      tap.jumps.addListener(() => jumps++);
      tap.jumped();
      expect(jumps, 1);
    });
  });

  group('PlayerScreen', () {
    Future<(FakePlayerEngine, _Source)> open(
      WidgetTester t, {
      bool filmHaptics = true,
    }) async {
      final haptics = Haptics(backend: FakeHapticsBackend())..supported = true;
      final service = FilmHaptics(
        backend: FakeFilmHapticsBackend(),
        haptics: haptics,
      )..enabled.value = true;
      await service.detect();
      final previous = FilmHaptics.debugReplace(service);
      addTearDown(() => FilmHaptics.debugReplace(previous));
      final source = _Source();
      final engine = FakePlayerEngine()..soundLevels = source;
      await t.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            request: const PlayRequest(uri: '/media/movie.mkv', title: 'Movie'),
            onProgress: (_, _) {},
            engineFactory: ({bool video = true}) => engine,
            filmHaptics: filmHaptics,
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      return (engine, source);
    }

    testWidgets('a film is measured while it plays, until the player closes', (
      t,
    ) async {
      final (_, source) = await open(t);
      expect(source.starts, 1);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(milliseconds: 100));
      expect(source.stops, 1);
    });

    testWidgets('in the background it stops', (t) async {
      final (_, source) = await open(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump(const Duration(milliseconds: 50));
      expect(source.stops, 0, reason: 'a banner over the film');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await t.pump(const Duration(milliseconds: 50));
      expect(source.stops, 1);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(milliseconds: 100));
    });

    testWidgets('a trailer or a stream does not take part', (t) async {
      final (_, source) = await open(t, filmHaptics: false);
      expect(source.starts, 0);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(milliseconds: 100));
    });
  });
}
