// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: how loud the film is, moment by moment, from libmpv.
//
// libmpv has no call that gives its samples away. Its filter chain can
// measure them, though: a side branch of an `af` filter mixes to mono, cuts
// the bass out, takes the level of every 12 ms and prints it with its time
// into a pipe. The film's own sound passes through unchanged.
import 'dart:async';
import 'dart:convert' show ascii;
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pa_haptics/pa_haptics.dart';

/// The `af` filter that measures, and what it prints.
class LevelFilter {
  LevelFilter._();

  static const int rate = 16000;

  /// Samples of a window: 12 ms, as [PcmWindowMeter.window].
  static const int samples = 192;

  /// The filter that prints into the open file [fd].
  ///
  /// First in the chain: there the subwoofer channel is still apart, and
  /// boost, equalizer and speed have not touched the sound. The mix to mono
  /// has the weights of [PcmWindowMeter.mixWeights]; both ends of it are
  /// float, so swresample does not scale it down. Channel 1 is the whole
  /// band, channel 2 the bass.
  static String build(int fd) {
    final graph =
        'asplit[a][b];'
        '[b]aformat=sample_fmts=fltp,'
        'aresample=$rate:ochl=mono:osf=fltp:lfe_mix_level=1,'
        'pan=stereo|c0=c0|c1=c0,'
        'lowpass=f=${PcmWindowMeter.lowBand.round()}:c=FR,'
        'asetnsamples=n=$samples:p=0,'
        'astats=metadata=1:reset=1:measure_perchannel=RMS_level'
        ':measure_overall=none,'
        // Two levels of escaping, the graph's and the option's.
        'ametadata=mode=print:direct=1:file=pipe\\\\:$fd,'
        'anullsink;'
        '[a]anull';
    // mpv's quoting by length: nothing inside needs escaping for mpv.
    return 'lavfi=%${graph.length}%$graph';
  }

  /// The `af` chain: the measuring, the processing of the profile, and the
  /// speed filter at the end.
  static String chain({
    String? tap,
    String processing = '',
    bool speed = false,
  }) => [
    ?tap,
    if (processing.isNotEmpty) processing,
    if (speed) 'scaletempo2',
  ].join(',');
}

/// Reads the lines of `ametadata=mode=print`:
///
///     frame:7    pts:1344    pts_time:0.084
///     lavfi.astats.1.RMS_level=-23.105214
///     lavfi.astats.2.RMS_level=-inf
class LevelParser {
  String _rest = '';
  int? _pts;
  double? _full;

  List<SoundWindow> add(Uint8List bytes) {
    final out = <SoundWindow>[];
    final lines = (_rest + ascii.decode(bytes, allowInvalid: true)).split('\n');
    _rest = lines.removeLast();
    for (final line in lines) {
      if (line.startsWith('frame:')) {
        _full = null;
        // `pts_time` has too few digits after an hour; `pts` is exact.
        final pts = _ptsOf.firstMatch(line)?.group(1);
        _pts = pts == null ? null : int.tryParse(pts);
      } else if (line.startsWith('lavfi.astats.1.RMS_level=')) {
        _full = _level(line);
      } else if (line.startsWith('lavfi.astats.2.RMS_level=')) {
        final pts = _pts, full = _full;
        if (pts == null || full == null) continue;
        _pts = null;
        out.add(
          SoundWindow(
            time: (pts + LevelFilter.samples / 2) / LevelFilter.rate,
            duration: LevelFilter.samples / LevelFilter.rate,
            full: full,
            low: _level(line),
          ),
        );
      }
    }
    return out;
  }

  static final _ptsOf = RegExp(r' pts:(-?\d+)\s');

  /// `-inf` and `nan` stand for silence.
  static double _level(String line) {
    final v = double.tryParse(line.substring(line.indexOf('=') + 1).trim());
    return v == null || !v.isFinite || v < SoundWindow.silence
        ? SoundWindow.silence
        : v;
  }
}

/// The way from the filter to Dart.
abstract interface class LevelPipe {
  /// The number of the end the filter writes to.
  int get writeEnd;

  /// What arrived since the last call.
  List<Uint8List> take();

  /// No new filter gets this pipe. What still writes is read to its end.
  void close();
}

/// A pipe of the system, emptied by an isolate of its own.
///
/// A full pipe stops libmpv's core, and a call into libmpv from the UI would
/// then wait for the core for ever; so the reading must not depend on the UI
/// isolate. The reader ends when the last filter has closed its end, which
/// also means that nobody ever writes into a pipe without a reader.
class SystemLevelPipe implements LevelPipe {
  SystemLevelPipe._(this.writeEnd, this._port) {
    _port.listen((message) {
      if (message is Uint8List) _received.add(message);
    });
  }

  @override
  final int writeEnd;
  final ReceivePort _port;
  List<Uint8List> _received = [];
  bool _closed = false;

  static Future<LevelPipe?> open() async {
    if (Platform.isWindows) return null;
    final (int, int)? ends;
    try {
      ends = _Posix.pipe();
    } on ArgumentError catch (e) {
      debugPrint('pa_player: no pipe for the sound levels: $e');
      return null;
    }
    if (ends == null) return null;
    final (readEnd, writeEnd) = ends;
    final port = ReceivePort();
    try {
      await Isolate.spawn(_drain, (
        readEnd,
        port.sendPort,
      ), debugName: 'sound levels');
    } catch (e) {
      debugPrint('pa_player: sound levels not read: $e');
      port.close();
      _Posix.close(readEnd);
      _Posix.close(writeEnd);
      return null;
    }
    return SystemLevelPipe._(writeEnd, port);
  }

  @override
  List<Uint8List> take() {
    if (_received.isEmpty) return const [];
    final all = _received;
    _received = [];
    return all;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _port.close();
    _received = [];
    _Posix.close(writeEnd);
  }

  static Future<void> _drain((int, SendPort) args) async {
    final (fd, port) = args;
    const room = 16 * 1024;
    final buffer = _Posix.malloc(room).cast<Uint8>();
    var quiet = 0;
    while (true) {
      final n = _Posix.read(fd, buffer.cast(), room);
      if (n == 0) break; // every writer is gone
      if (n > 0) {
        quiet = 0;
        port.send(Uint8List.fromList(buffer.asTypedList(n)));
        if (n == room) continue;
      } else {
        quiet++;
      }
      // Sound comes in pieces of 20 ms and more; while paused, nothing.
      await Future<void>.delayed(Duration(milliseconds: quiet > 50 ? 100 : 20));
    }
    _Posix.free(buffer.cast());
    _Posix.close(fd);
  }
}

class _Posix {
  _Posix._();

  static final _process = DynamicLibrary.process();
  static final malloc = _process
      .lookupFunction<
        Pointer<Void> Function(Size),
        Pointer<Void> Function(int)
      >('malloc');
  static final free = _process
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  static final read = _process
      .lookupFunction<
        IntPtr Function(Int, Pointer<Void>, Size),
        int Function(int, Pointer<Void>, int)
      >('read');
  static final close = _process
      .lookupFunction<Int Function(Int), int Function(int)>('close');
  static final _pipe = _process
      .lookupFunction<
        Int Function(Pointer<Int32>),
        int Function(Pointer<Int32>)
      >('pipe');
  static final _fcntl = _process
      .lookupFunction<
        Int Function(Int, Int, VarArgs<(Int,)>),
        int Function(int, int, int)
      >('fcntl');

  static const _setFlags = 4; // F_SETFL
  static int get _nonBlocking =>
      Platform.isMacOS || Platform.isIOS ? 0x4 : 0x800; // O_NONBLOCK

  /// The two ends (read, write); reading never waits. Null: the system
  /// gave none.
  static (int, int)? pipe() {
    final memory = malloc(8);
    try {
      final ends = memory.cast<Int32>();
      if (_pipe(ends) != 0) return null;
      final readEnd = ends[0], writeEnd = ends[1];
      if (_fcntl(readEnd, _setFlags, _nonBlocking) == -1) {
        close(readEnd);
        close(writeEnd);
        return null;
      }
      return (readEnd, writeEnd);
    } finally {
      free(memory);
    }
  }
}

/// The sound of a libmpv player for [FilmHapticsSession].
class MpvLevelTap implements FilmSoundSource {
  MpvLevelTap({
    required this.setTap,
    required this.audioPts,
    this.openPipe = SystemLevelPipe.open,
  });

  /// Puts the filter first in `af`, null takes it out; false: not possible.
  final Future<bool> Function(String? filter) setTap;

  /// mpv's `audio-pts`: the place heard now. It counts the buffer and the
  /// latency the system reports for its output, and is on the same timeline
  /// as the times of the filter.
  final Future<double?> Function() audioPts;

  final Future<LevelPipe?> Function() openPipe;

  final _Jumps _jumps = _Jumps();
  LevelPipe? _pipe;
  LevelParser _parser = LevelParser();
  Future<void> _step = Future.value();

  @override
  Listenable get jumps => _jumps;

  /// The player sought or opened something else.
  void jumped() => _jumps.fire();

  @override
  Future<bool> start() => _next(() async {
    if (_pipe != null) return true;
    final pipe = await openPipe();
    if (pipe == null) return false;
    if (!await setTap(LevelFilter.build(pipe.writeEnd))) {
      pipe.close();
      return false;
    }
    _parser = LevelParser();
    _pipe = pipe;
    return true;
  });

  @override
  List<SoundWindow> read() => [
    for (final bytes in _pipe?.take() ?? const <Uint8List>[])
      ..._parser.add(bytes),
  ];

  @override
  Future<double?> heard() => audioPts();

  /// The filter goes first: a filter made after the pipe is closed would
  /// find another file under its number.
  @override
  Future<void> stop() => _next(() async {
    final pipe = _pipe;
    if (pipe == null) return;
    _pipe = null;
    try {
      await setTap(null);
    } finally {
      pipe.close();
    }
  });

  Future<T> _next<T>(Future<T> Function() step) {
    final result = _step.then((_) => step());
    _step = result.then((_) {}, onError: (Object _) {});
    return result;
  }
}

class _Jumps extends ChangeNotifier {
  void fire() => notifyListeners();
}
