// SPDX-License-Identifier: MPL-2.0
//
// BUG-417: «the file is damaged» about a server that is off. No widget tests
// here: their binding answers every HTTP request itself.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/source_check.dart';

void main() {
  group('the source of a file is asked', () {
    Future<SourceAnswer> answer(void Function(HttpRequest r) serve) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen(serve);
      try {
        return await askSource(
          'http://127.0.0.1:${server.port}/t/1/a.mkv',
          timeout: const Duration(seconds: 2),
        );
      } finally {
        await server.close(force: true);
      }
    }

    Future<SourceAnswer> status(int code) => answer(
      (r) => r.response
        ..statusCode = code
        ..close(),
    );

    test('a file that is there', () async {
      String? range;
      final a = await answer((r) {
        range = r.headers.value('range');
        r.response
          ..statusCode = 206
          ..add([0])
          ..close();
      });
      expect(a, SourceAnswer.gives);
      expect(range, 'bytes=0-0', reason: 'one byte, not the film');
      expect(await status(416), SourceAnswer.gives, reason: 'an empty file');
    });

    test('a file that is gone or closed', () async {
      expect(await status(404), SourceAnswer.refuses);
      expect(await status(403), SourceAnswer.refuses);
    });

    test('a server that is away', () async {
      expect(await status(502), SourceAnswer.away);
      expect(await status(504), SourceAnswer.away);
      // The answer begins and breaks off, as when the server goes away.
      expect(
        await answer((r) async {
          final socket = await r.response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 206 Partial Content\r\nContent-Length: 1\r\n\r\n',
          );
          await socket.flush();
          socket.destroy();
        }),
        SourceAnswer.away,
      );
      expect(await answer((_) {}), SourceAnswer.away, reason: 'silence');
      expect(
        await askSource('http://127.0.0.1:1/a.mkv'),
        SourceAnswer.away,
        reason: 'nobody there',
      );
    });

    test('what is said then', () {
      const damaged = PlaybackError(PlaybackErrorCode.unsupportedFormat, 'x');
      expect(
        explained(damaged, SourceAnswer.away),
        const PlaybackError(PlaybackErrorCode.sourceAway, 'x'),
      );
      expect(
        explained(damaged, SourceAnswer.refuses),
        const PlaybackError(PlaybackErrorCode.openFailed, 'x'),
      );
      expect(explained(damaged, SourceAnswer.gives), damaged);
    });

    test('only files of a server, and only when it may be the reason', () {
      const damaged = PlaybackError(PlaybackErrorCode.unsupportedFormat);
      const none = PlaybackError(PlaybackErrorCode.nothingToPlay);
      const uri = 'http://127.0.0.1:4000/t/2';
      expect(worthAsking(damaged, '$uri/a.mkv'), isTrue);
      expect(worthAsking(none, '$uri/a.mkv'), isFalse);
      expect(worthAsking(damaged, '$uri/W3EAY0~Q.MKV'), isFalse);
      expect(worthAsking(damaged, '/media/a.mkv'), isFalse);
      expect(worthAsking(damaged, null), isFalse);
    });
  });
}
