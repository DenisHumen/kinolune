// SPDX-License-Identifier: MPL-2.0
//
// BUG-352 and BUG-354 on real libmpv: a server that goes away before a seek
// out of the buffer, and quick steps; and another film opened over the one
// that plays.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG=<ffmpeg> are set:
//   PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> \
//     LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/seek_lost_libmpv_test.dart
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pa_player/pa_player.dart';

final _enabled = Platform.environment['PA_LIBMPV_TESTS'] == '1';
final _ffmpeg = Platform.environment['PA_TEST_FFMPEG'];
const _asked = Duration(seconds: 180);

/// Gives the start and the index of a file and waits with the rest, until it
/// is [off]: then every connection is refused.
class _Server {
  _Server(this.bytes, this._server) {
    unawaited(_server.forEach(_serve));
  }

  static Future<_Server> of(List<int> bytes) async =>
      _Server(bytes, await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final List<int> bytes;
  final HttpServer _server;
  final _open = <Socket>{};
  bool _off = false;

  /// All of it is there.
  bool whole = false;

  String get uri => 'http://127.0.0.1:${_server.port}/lost.mkv';

  set off(bool v) {
    _off = v;
    if (!v) return;
    for (final s in _open) {
      s.destroy();
    }
    _open.clear();
  }

  Future<void> _serve(HttpRequest q) async {
    final range = RegExp(
      r'bytes=(\d+)-',
    ).firstMatch(q.headers.value('range') ?? '');
    final from = int.parse(range?.group(1) ?? '0');
    final socket = await q.response.detachSocket(writeHeaders: false);
    if (_off) return socket.destroy();
    _open.add(socket);
    unawaited(socket.done.catchError((Object _) {}));
    socket.write(
      'HTTP/1.1 206 Partial Content\r\n'
      'Accept-Ranges: bytes\r\n'
      'Content-Type: video/x-matroska\r\n'
      'Content-Length: ${bytes.length - from}\r\n'
      'Content-Range: bytes $from-${bytes.length - 1}/${bytes.length}'
      '\r\n\r\n',
    );
    final part = bytes.length ~/ 3;
    socket.add(bytes.sublist(from, whole || from >= part ? null : part));
  }

  Future<void> close() async {
    off = true;
    await _server.close(force: true);
  }
}

void main() {
  final skip = _enabled && _ffmpeg != null
      ? false
      : 'set PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG';
  late Directory tmp;

  setUp(() async {
    mk.MediaKit.ensureInitialized(
      libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
    );
    tmp = await Directory.systemTemp.createTemp('pa_bug352_');
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<File> film({required bool video, int rate = 24}) async {
    final path = '${tmp.path}/Lost.Test.2026.mkv';
    final made = await Process.run(_ffmpeg!, [
      ...['-v', 'error', '-y'],
      if (video) ...[
        ...[
          '-f',
          'lavfi',
          '-i',
          'testsrc2=size=320x240:rate=$rate:duration=240',
        ],
      ],
      ...['-f', 'lavfi', '-i', 'sine=frequency=440:duration=240'],
      ...['-c:v', 'mpeg4', '-c:a', 'flac', path],
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    return File(path);
  }

  MediaKitEngine engine() => MediaKitEngine(
    video: false,
    mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
  );

  Future<void> until(bool Function() done, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('not in time: $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  for (final video in [true, false]) {
    test(
      'a seek with the server gone keeps the place (${video ? 'a film' : 'a '
                'book'})',
      () async {
        final server = await _Server.of(
          await (await film(video: video)).readAsBytes(),
        );
        final e = engine();
        final seen = <Duration>{};
        try {
          await e.open([server.uri], autoLoadSubtitles: false);
          await until(
            () => e.state.value.position > const Duration(seconds: 2),
            'the start',
          );
          server.off = true;
          e.state.addListener(() => seen.add(e.state.value.position));
          await e.seek(_asked);
          await until(() => e.state.value.completed, 'the stop');
          await Future<void>.delayed(const Duration(seconds: 2));
          final s = e.state.value;
          expect(s.completed, isTrue);
          expect(s.playing, isFalse);
          expect(s.nearEnd, isFalse);
          expect(seen, {_asked}, reason: 'no moment at the end');

          // Retry: opened again there.
          server
            ..off = false
            ..whole = true;
          await e.open([server.uri], start: _asked, autoLoadSubtitles: false);
          await until(
            () =>
                e.state.value.duration > Duration.zero &&
                e.state.value.position > _asked + const Duration(seconds: 1),
            'the rest',
          );
          expect(
            e.state.value.position,
            lessThan(const Duration(seconds: 190)),
          );
          // The true end is still the end.
          await e.seek(const Duration(seconds: 238));
          await until(() => e.state.value.completed, 'the end');
          await Future<void>.delayed(const Duration(milliseconds: 300));
          expect(e.state.value.nearEnd, isTrue);
        } finally {
          await e.dispose();
          await server.close();
        }
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  test(
    'quick steps add up',
    () async {
      final file = await film(video: true);
      final e = engine();
      const step = Duration(seconds: 10);
      Duration at() => e.state.value.position;
      try {
        await e.open([file.path], autoLoadSubtitles: false);
        await until(() => at() > Duration.zero, 'the start');
        await e.pause();
        await e.seek(const Duration(seconds: 20));
        // As the page does it: without waiting for the engine.
        for (final by in [step, step, step, step, -step, step]) {
          unawaited(e.seek(at() + by));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(at().inMilliseconds, closeTo(60000, 100));
      } finally {
        await e.dispose();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'a film opened over another one does not start at its place',
    () async {
      // The more frames, the likelier one of the old film comes late.
      final file = await film(video: true, rate: 60);
      final other = File('${tmp.path}/Other.Test.2026.mkv');
      const length = Duration(seconds: 230);
      final cut = await Process.run(_ffmpeg!, [
        ...['-v', 'error', '-i', file.path, '-t', '${length.inSeconds}'],
        ...['-c', 'copy', other.path],
      ]);
      expect(cut.exitCode, 0, reason: '${cut.stderr}');
      final e = engine();
      const far = Duration(seconds: 200);
      EngineState s() => e.state.value;
      try {
        for (var i = 0; i < 40; i++) {
          final list = i.isEven;
          await e.open(
            [file.path, if (list) other.path],
            start: far,
            autoLoadSubtitles: false,
          );
          await until(
            () => s().duration > Duration.zero && s().position > far,
            'the old film',
          );
          // The next entry of a playlist, or another film.
          final wrong = <Duration>[];
          void watch() {
            final off = (s().duration - length).abs();
            if (off < const Duration(seconds: 1) && s().position > far) {
              wrong.add(s().position);
            }
          }

          var started = false;
          void first() => started |=
              s().position > Duration.zero &&
              s().position < const Duration(seconds: 5);
          e.state
            ..addListener(watch)
            ..addListener(first);
          if (list) {
            await e.jump(1);
          } else {
            await e.open([other.path], autoLoadSubtitles: false);
          }
          await until(() => started, 'the new film');
          e.state
            ..removeListener(watch)
            ..removeListener(first);
          expect(wrong, isEmpty, reason: 'try $i, ${list ? 'jump' : 'open'}');
        }
      } finally {
        await e.dispose();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
