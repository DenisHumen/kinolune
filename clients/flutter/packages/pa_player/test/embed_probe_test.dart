// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-001: the ADR-0009 measurement probe (no libmpv needed).

import 'dart:convert' show jsonDecode;

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/embed_probe.dart';

void main() {
  group('EmbedProbeConfig.fromEnvironment', () {
    test('is off without the variable, with 0 and with an empty value', () {
      expect(EmbedProbeConfig.fromEnvironment(const {}), isNull);
      expect(
        EmbedProbeConfig.fromEnvironment(const {'KINOLUNE_EMBED_PROBE': '0'}),
        isNull,
      );
      expect(
        EmbedProbeConfig.fromEnvironment(const {'KINOLUNE_EMBED_PROBE': ' '}),
        isNull,
      );
    });

    test('takes seconds, defaults to 15 and keeps a 3 s warm-up', () {
      final c = EmbedProbeConfig.fromEnvironment(const {
        'KINOLUNE_EMBED_PROBE': '30',
        'KINOLUNE_EMBED_PROBE_EXIT': '1',
      })!;
      expect(c.duration, const Duration(seconds: 30));
      expect(c.window, const Duration(seconds: 27));
      expect(c.exitWhenDone, isTrue);
      final d = EmbedProbeConfig.fromEnvironment(const {
        'KINOLUNE_EMBED_PROBE': '1',
      })!;
      expect(d.duration, const Duration(seconds: 15));
      expect(d.exitWhenDone, isFalse);
    });

    test('a short run keeps half of it as the window', () {
      final c = EmbedProbeConfig.fromEnvironment(const {
        'KINOLUNE_EMBED_PROBE': '4',
      })!;
      expect(c.warmup, const Duration(seconds: 2));
      expect(c.window, const Duration(seconds: 2));
    });
  });

  test('embedSession tells Wayland from X11 the way GDK does', () {
    expect(embedSession('windows', const {}), 'windows');
    expect(embedSession('macos', const {}), 'macos');
    expect(
      embedSession('linux', const {'WAYLAND_DISPLAY': 'wayland-0'}),
      'wayland',
    );
    expect(
      embedSession('linux', const {
        'WAYLAND_DISPLAY': 'wayland-0',
        'DISPLAY': ':0',
        'GDK_BACKEND': 'x11',
      }),
      'x11',
    );
    expect(embedSession('linux', const {'DISPLAY': ':1'}), 'x11');
  });

  test('linuxCpuSeconds reads utime + stime after a comm with spaces', () {
    // pid (comm) state ppid pgrp session tty tpgid flags minflt cminflt
    // majflt cmajflt utime stime ...
    const stat =
        '4242 (kino lune) S 1 4242 4242 0 -1 4194560 100 0 0 0 250 50 0 0 20';
    expect(linuxCpuSeconds(stat), closeTo(3.0, 1e-9));
    expect(linuxCpuSeconds('garbage'), isNull);
  });

  test('psCpuSeconds parses the macOS cputime column', () {
    expect(psCpuSeconds('   0:03.08\n'), closeTo(3.08, 1e-9));
    expect(psCpuSeconds('1:02:03.50'), closeTo(3723.5, 1e-9));
    expect(psCpuSeconds('1-00:00:01'), closeTo(86401, 1e-9));
    expect(psCpuSeconds(''), isNull);
  });

  test('summarizeEmbedProbe counts the window only', () {
    final r = summarizeEmbedProbe(
      session: 'wayland',
      window: const Duration(seconds: 10),
      start: const {'frame-drop-count': '7', 'vo-delayed-frame-count': '1'},
      end: const {
        'frame-drop-count': '9',
        'vo-delayed-frame-count': '1',
        'current-vo': 'libmpv',
        'hwdec-current': 'vaapi',
        'container-fps': '23.976',
      },
      fpsSamples: const [23.9, 24.0, 23.6],
      frames: const [
        ProbeFrame(buildMs: 2, rasterMs: 4),
        ProbeFrame(buildMs: 3, rasterMs: 20),
      ],
      cpuStart: 1.0,
      cpuEnd: 2.5,
      maxRssBytes: 2048 * 1024,
    );
    expect(r['mode'], 'texture');
    expect(r['embedder'], 'media_kit');
    expect(r['session'], 'wayland');
    expect(r['drops_in_window'], 2);
    expect(r['vo_delayed_in_window'], 0);
    expect(r.containsKey('decoder_drops_in_window'), isFalse);
    expect(r['estimated-vf-fps'] as double, closeTo(23.833, 1e-3));
    expect(r['estimated-vf-fps_min'], 23.6);
    expect(r['container-fps'], 23.976);
    expect(r['cpu_percent_one_core'] as double, closeTo(15, 1e-9));
    expect(r['max_rss_kb'], 2048);
    expect(r['flutter_frames_in_window'], 2);
    expect(r['flutter_raster_ms_max'], 20);
    expect(r['flutter_janky_frames'], 1);
    expect(r['current-vo'], 'libmpv');
    expect(r['hwdec-current'], 'vaapi');
    final line = spikeResultLine(r);
    expect(line, startsWith('SPIKE_RESULT {'));
    expect(jsonDecode(line.substring('SPIKE_RESULT '.length)), r);
  });

  test('an output of its own is the native mode', () {
    final r = summarizeEmbedProbe(
      session: 'windows',
      window: const Duration(seconds: 10),
      start: const {},
      end: const {'current-vo': 'gpu-next', 'current-gpu-context': 'd3d11'},
      fpsSamples: const [],
      frames: const [],
    );
    expect(r['mode'], 'native');
  });

  test('a longer warm-up does not shorten the window', () {
    final c = EmbedProbeConfig.fromEnvironment(const {
      'KINOLUNE_EMBED_PROBE': '20',
      'KINOLUNE_EMBED_PROBE_WARMUP': '8',
    })!;
    expect(c.warmup, const Duration(seconds: 8));
    expect(c.window, const Duration(seconds: 20));
  });

  test('EmbedProbe prints one result over the mpv properties', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    var drops = 0;
    final lines = <String>[];
    final probe = EmbedProbe(
      const EmbedProbeConfig(
        duration: Duration(seconds: 1),
        warmup: Duration.zero,
      ),
      (name) async => switch (name) {
        'frame-drop-count' => '${drops++}',
        'estimated-vf-fps' => '30.0',
        'current-vo' => 'libmpv',
        _ => null,
      },
      out: lines.add,
    );
    probe.start();
    probe.start(); // a second open does not start a second run
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(lines, hasLength(1));
    final r = jsonDecode(lines.single.substring('SPIKE_RESULT '.length));
    expect(r['current-vo'], 'libmpv');
    expect(r['estimated-vf-fps'], 30.0);
    expect(r['drops_in_window'], 1);
  });

  test('a cancelled EmbedProbe prints nothing', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final lines = <String>[];
    final probe = EmbedProbe(
      const EmbedProbeConfig(
        duration: Duration(seconds: 1),
        warmup: Duration.zero,
      ),
      (name) async => '1',
      out: lines.add,
    );
    probe.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    probe.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(lines, isEmpty);
  });
}
