// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-001 / ADR-0009: measurement probe for libmpv inside the Flutter
// desktop app. The throw-away spike (tools/desktop-player-spike) measured
// the Texture path with its own embedder code on Linux only; this probe
// measures the path the app really ships (media_kit: render API → texture)
// on Linux, Windows and macOS with the same `SPIKE_RESULT {json}` line, so
// PLAY-DSK-009 can fill the ADR tables from a release build.
//
// Off unless the environment asks for it:
//
//   KINOLUNE_EMBED_PROBE=15 KINOLUNE_EMBED_PROBE_EXIT=1 kinolune clip.mkv
//
// KINOLUNE_EMBED_PROBE_WARMUP=8 leaves time to go to full screen first.
//
// Nothing changes in playback: the probe only reads mpv properties, Flutter
// frame timings and the process CPU time, then prints one line.

import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io' show Platform, Process, ProcessInfo, File, exit, pid, stdout;
import 'dart:ui' show FrameTiming;

import 'package:flutter/scheduler.dart' show SchedulerBinding;

import 'mpv_stats.dart' show MpvProperty;

/// What the environment asked the probe to do; null means «off».
class EmbedProbeConfig {
  const EmbedProbeConfig({
    this.duration = const Duration(seconds: 15),
    this.warmup = const Duration(seconds: 3),
    this.exitWhenDone = false,
  });

  /// From `KINOLUNE_EMBED_PROBE` (seconds of playback to measure, `1` or
  /// any non-number means the default 15 s) and `KINOLUNE_EMBED_PROBE_EXIT`
  /// (`1`: quit the app after printing, for scripted runs). Null when the
  /// probe is not asked for or explicitly off (`0`, empty).
  /// `KINOLUNE_EMBED_PROBE_WARMUP` is the time before the window, on top of
  /// its length: to put the player into the state to measure.
  static EmbedProbeConfig? fromEnvironment(Map<String, String> env) {
    final raw = env['KINOLUNE_EMBED_PROBE']?.trim() ?? '';
    if (raw.isEmpty || raw == '0' || raw.toLowerCase() == 'false') {
      return null;
    }
    final seconds = int.tryParse(raw);
    var duration = seconds == null || seconds <= 1
        ? const Duration(seconds: 15)
        : Duration(seconds: seconds);
    // The first seconds open the file, build the VO and fill the cache:
    // not what the ADR compares. Short runs keep at least half a window.
    var warmup = duration.inSeconds >= 6
        ? const Duration(seconds: 3)
        : Duration(milliseconds: duration.inMilliseconds ~/ 2);
    final asked = int.tryParse(
      env['KINOLUNE_EMBED_PROBE_WARMUP']?.trim() ?? '',
    );
    if (asked != null && asked >= 0) {
      warmup = Duration(seconds: asked);
      duration += warmup;
    }
    return EmbedProbeConfig(
      duration: duration,
      warmup: warmup,
      exitWhenDone: env['KINOLUNE_EMBED_PROBE_EXIT']?.trim() == '1',
    );
  }

  /// Total time from the start of playback to the result.
  final Duration duration;

  /// Time skipped before the measured window starts.
  final Duration warmup;

  /// Quit the process after the result is printed.
  final bool exitWhenDone;

  /// Length of the measured window.
  Duration get window => duration - warmup;
}

/// The windowing system the app runs on: `wayland`, `x11`, `windows`,
/// `macos` (ADR-0009 tables are split by it).
String embedSession(String os, Map<String, String> env) {
  if (os != 'linux') return os;
  // GDK picks Wayland when WAYLAND_DISPLAY is set unless told otherwise.
  final gdk = env['GDK_BACKEND']?.toLowerCase() ?? '';
  if (gdk.startsWith('x11')) return 'x11';
  if (gdk.startsWith('wayland')) return 'wayland';
  if ((env['WAYLAND_DISPLAY'] ?? '').isNotEmpty) return 'wayland';
  if ((env['DISPLAY'] ?? '').isNotEmpty) return 'x11';
  return env['XDG_SESSION_TYPE'] ?? 'unknown';
}

/// CPU seconds (user + system) from `/proc/self/stat` on Linux; [clkTck]
/// is `sysconf(_SC_CLK_TCK)`, 100 on every Linux the app supports.
double? linuxCpuSeconds(String procStat, {int clkTck = 100}) {
  // Field 2 (comm) is in parentheses and may hold spaces: split after it.
  final close = procStat.lastIndexOf(')');
  if (close < 0) return null;
  final fields = procStat.substring(close + 1).trim().split(RegExp(r'\s+'));
  // After comm the fields start at 3 (state): utime is 14, stime is 15.
  if (fields.length < 13) return null;
  final utime = int.tryParse(fields[11]);
  final stime = int.tryParse(fields[12]);
  if (utime == null || stime == null) return null;
  return (utime + stime) / clkTck;
}

/// CPU seconds from `ps -o cputime=` on macOS: `[[dd-]hh:]mm:ss[.ss]`.
double? psCpuSeconds(String cputime) {
  var s = cputime.trim();
  if (s.isEmpty) return null;
  var days = 0;
  final dash = s.indexOf('-');
  if (dash > 0) {
    days = int.tryParse(s.substring(0, dash)) ?? 0;
    s = s.substring(dash + 1);
  }
  final parts = s.split(':');
  var total = 0.0;
  for (final p in parts) {
    final v = double.tryParse(p);
    if (v == null) return null;
    total = total * 60 + v;
  }
  return days * 86400 + total;
}

/// CPU seconds of this process, or null where it cannot be read.
Future<double?> processCpuSeconds() async {
  try {
    if (Platform.isLinux) {
      return linuxCpuSeconds(await File('/proc/self/stat').readAsString());
    }
    if (Platform.isMacOS) {
      final r = await Process.run('ps', ['-o', 'cputime=', '-p', '$pid']);
      return psCpuSeconds('${r.stdout}');
    }
    if (Platform.isWindows) {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        '(Get-Process -Id $pid).TotalProcessorTime.TotalSeconds',
      ]);
      return double.tryParse('${r.stdout}'.trim().replaceAll(',', '.'));
    }
  } catch (_) {
    // A probe never breaks playback.
  }
  return null;
}

/// Flutter frame cost, milliseconds: one entry per presented frame.
class ProbeFrame {
  const ProbeFrame({required this.buildMs, required this.rasterMs});

  ProbeFrame.of(FrameTiming t)
    : buildMs = t.buildDuration.inMicroseconds / 1000,
      rasterMs = t.rasterDuration.inMicroseconds / 1000;

  final double buildMs;
  final double rasterMs;
}

/// The `SPIKE_RESULT` object: [start] and [end] are mpv properties at the
/// edges of the window, [fpsSamples] `estimated-vf-fps` once a second.
Map<String, Object?> summarizeEmbedProbe({
  required String session,
  required Duration window,
  required Map<String, String?> start,
  required Map<String, String?> end,
  required List<double> fpsSamples,
  required List<ProbeFrame> frames,
  double? cpuStart,
  double? cpuEnd,
  int? maxRssBytes,
}) {
  double? n(Map<String, String?> m, String k) => double.tryParse(m[k] ?? '');
  double? delta(String k) {
    final a = n(start, k);
    final b = n(end, k);
    return a == null || b == null ? null : b - a;
  }

  double? avg(Iterable<double> xs) =>
      xs.isEmpty ? null : xs.reduce((a, b) => a + b) / xs.length;
  double? max(Iterable<double> xs) =>
      xs.isEmpty ? null : xs.reduce((a, b) => a > b ? a : b);

  final windowS = window.inMicroseconds / 1e6;
  final cpu = cpuStart == null || cpuEnd == null || windowS <= 0
      ? null
      : 100 * (cpuEnd - cpuStart) / windowS;
  final raster = [for (final f in frames) f.rasterMs];
  final build = [for (final f in frames) f.buildMs];
  // A frame over 16.7 ms misses a 60 Hz vsync.
  final janky = frames.where((f) => f.rasterMs > 16.7 || f.buildMs > 16.7);
  final result = <String, Object?>{
    // Any other output of libmpv than the render API is a window of its own.
    'mode': (end['current-vo'] ?? 'libmpv') == 'libmpv' ? 'texture' : 'native',
    'embedder': 'media_kit',
    'session': session,
    'os': Platform.operatingSystem,
    'window_s': windowS,
    'estimated-vf-fps': avg(fpsSamples),
    'estimated-vf-fps_min': fpsSamples.isEmpty
        ? null
        : fpsSamples.reduce((a, b) => a < b ? a : b),
    'container-fps': n(end, 'container-fps'),
    'drops_in_window': delta('frame-drop-count'),
    'decoder_drops_in_window': delta('decoder-frame-drop-count'),
    'vo_delayed_in_window': delta('vo-delayed-frame-count'),
    'mistimed_in_window': delta('mistimed-frame-count'),
    'avsync': n(end, 'avsync'),
    'cpu_percent_one_core': cpu,
    'max_rss_kb': maxRssBytes == null ? null : maxRssBytes ~/ 1024,
    'flutter_frames_in_window': frames.length,
    'flutter_fps': windowS <= 0 ? null : frames.length / windowS,
    'flutter_raster_ms_avg': avg(raster),
    'flutter_raster_ms_max': max(raster),
    'flutter_build_ms_avg': avg(build),
    'flutter_janky_frames': frames.isEmpty ? null : janky.length,
    for (final k in _infoProps) k: end[k],
  };
  result.removeWhere((_, v) => v == null);
  return result;
}

/// The result as one line for scripts (`grep SPIKE_RESULT`).
String spikeResultLine(Map<String, Object?> result) =>
    'SPIKE_RESULT ${jsonEncode(result)}';

/// Counters read at both edges of the window.
const _counterProps = [
  'frame-drop-count',
  'decoder-frame-drop-count',
  'vo-delayed-frame-count',
  'mistimed-frame-count',
];

/// Numbers read at the end of the window.
const _numberProps = ['container-fps', 'avsync'];

/// Descriptive properties copied into the result as they are at the end.
const _infoProps = [
  'current-vo',
  'current-gpu-context',
  'hwdec-current',
  'video-codec',
  'video-params/pixelformat',
  'video-params/gamma',
  'video-params/primaries',
  'video-out-params/gamma',
  'video-target-params/gamma',
  'dwidth',
  'dheight',
  'osd-width',
  'osd-height',
  'mpv-version',
  'ffmpeg-version',
];

/// Runs one measurement over an engine's mpv properties and prints the
/// result. Started by the engine after the first `open`.
class EmbedProbe {
  EmbedProbe(this.config, this._prop, {void Function(String line)? out})
    : _out = out ?? stdout.writeln;

  final EmbedProbeConfig config;
  final MpvProperty _prop;
  final void Function(String line) _out;

  Timer? _timer;
  final Completer<void> _done = Completer<void>();
  bool _started = false;
  bool _cancelled = false;
  final List<ProbeFrame> _frames = [];
  final List<double> _fps = [];
  bool _recordFrames = false;

  void _onTimings(List<FrameTiming> timings) {
    if (!_recordFrames) return;
    for (final t in timings) {
      _frames.add(ProbeFrame.of(t));
    }
  }

  Future<Map<String, String?>> _read(Iterable<String> names) async => {
    for (final n in names) n: await _safe(n),
  };

  Future<String?> _safe(String name) async {
    try {
      final v = (await _prop(name))?.trim();
      return v == null || v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  /// Starts once; later calls (next file of a playlist) do nothing.
  void start() {
    if (_started || _cancelled) return;
    _started = true;
    unawaited(_run());
  }

  Future<void> _run() async {
    await Future<void>.delayed(config.warmup);
    if (_cancelled) return;
    final binding = SchedulerBinding.instance;
    binding.addTimingsCallback(_onTimings);
    try {
      final start = await _read(_counterProps);
      final cpuStart = await processCpuSeconds();
      final watch = Stopwatch()..start();
      _recordFrames = true;
      _timer = Timer.periodic(const Duration(seconds: 1), (t) async {
        final fps = double.tryParse(await _safe('estimated-vf-fps') ?? '');
        if (fps != null && fps.isFinite) _fps.add(fps);
        if (watch.elapsed >= config.window && !_done.isCompleted) {
          t.cancel();
          _done.complete();
        }
      });
      await _done.future;
      _recordFrames = false;
      if (_cancelled) return;
      final end = await _read([
        ..._counterProps,
        ..._numberProps,
        ..._infoProps,
      ]);
      final cpuEnd = await processCpuSeconds();
      watch.stop();
      _out(
        spikeResultLine(
          summarizeEmbedProbe(
            session: embedSession(
              Platform.operatingSystem,
              Platform.environment,
            ),
            window: watch.elapsed,
            start: start,
            end: end,
            fpsSamples: _fps,
            frames: _frames,
            cpuStart: cpuStart,
            cpuEnd: cpuEnd,
            maxRssBytes: ProcessInfo.maxRss,
          ),
        ),
      );
    } finally {
      binding.removeTimingsCallback(_onTimings);
    }
    if (config.exitWhenDone && !_cancelled) exit(0);
  }

  /// Stops without a result (the player closed first).
  void cancel() {
    _cancelled = true;
    _timer?.cancel();
    if (!_done.isCompleted) _done.complete();
  }
}
