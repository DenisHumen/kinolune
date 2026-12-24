// SPDX-License-Identifier: MPL-2.0
//
// BUG-265: subtitle files in old encodings reach libmpv as UTF-8. The same
// cases are in SidecarSubtitlesTests.swift of AlphaPlayerKit.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/subtitles/subtitle_text.dart';

const _head = '1\r\n00:00:00,500 --> 00:00:04,000\r\n';

/// «Ёлки-палки» in Windows-1251.
const _fir = [0xA8, 0xEB, 0xEA, 0xE8, 0x2D, 0xEF, 0xE0, 0xEB, 0xEA, 0xE8];

List<int> _srt(List<int> line) => [...ascii.encode(_head), ...line, 13, 10];

void main() {
  test('Windows-1251, Windows-1252 and Latin-1', () {
    for (final (bytes, text) in [
      (_fir, 'Ёлки-палки'),
      // The letters of Ukrainian lie apart from the alphabet.
      (
        [
          0xAF,
          0xBF,
          0x20,
          0xF2,
          0xF3,
          0xF2,
          0x20,
          0xED,
          0xE5,
          0xEC,
          0xE0,
          0xBA,
        ],
        'Її тут немає',
      ),
      (latin1.encode('Où est-il passé ?'), 'Où est-il passé ?'),
      (latin1.encode('Für größere Füße'), 'Für größere Füße'),
      (latin1.encode('Não, a situação é má'), 'Não, a situação é má'),
      ([0x93, ...latin1.encode('Où ça'), 0x85, 0x94], '“Où ça…”'),
      ([..._fir, 0x98], 'Ёлки-палки\ufffd'),
    ]) {
      expect(recodedSubtitle(_srt(bytes)), '$_head$text\r\n');
    }
  });

  test('UTF-16 with a byte order mark, even cut short', () {
    const text =
        '$_head'
        'Ёлки-палки\r\n';
    final little = [
      0xFF,
      0xFE,
      for (final u in text.codeUnits) ...[u & 0xFF, u >> 8],
    ];
    final big = [
      0xFE,
      0xFF,
      for (final u in text.codeUnits) ...[u >> 8, u & 0xFF],
    ];
    expect(recodedSubtitle(little), text);
    expect(recodedSubtitle(big), text);
    expect(recodedSubtitle([...little, 0x41]), text);
  });

  test('UTF-8, whole or slightly damaged, is left alone', () {
    final utf = _srt(utf8.encode('Ёлки-палки'));
    expect(recodedSubtitle(utf), isNull);
    expect(recodedSubtitle([0xEF, 0xBB, 0xBF, ...utf]), isNull);
    expect(recodedSubtitle([...utf, 0xFF]), isNull);
    expect(recodedSubtitle(const []), isNull);
  });

  group('copies', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pa_subtitles_'));
    tearDown(() => dir.deleteSync(recursive: true));

    String file(String name, List<int> bytes) => (File(
      '${dir.path}${Platform.pathSeparator}$name',
    )..writeAsBytesSync(bytes)).path;

    test('only a text file in another encoding gets one', () async {
      final copies = SubtitleCopies();
      final old = file('a.ru.SRT', _srt(_fir));
      for (final uri in [old, Uri.file(old).toString()]) {
        final copy = await copies.readable(uri);
        expect(copy, isNot(uri));
        expect(copy, endsWith('a.ru.SRT'));
        expect(File(copy).readAsStringSync(), contains('Ёлки-палки'));
      }
      for (final uri in [
        file('b.srt', _srt(utf8.encode('Ёлки-палки'))),
        file('b.sup', _srt(_fir)),
        '${dir.path}/missing.srt',
        'edl://a.srt',
        '',
      ]) {
        expect(await copies.readable(uri), uri);
      }

      final copy = await copies.readable(old);
      await copies.clear();
      expect(File(copy).existsSync(), isFalse);
      expect(await copies.readable(old), old, reason: 'the film is closed');
    });

    test('a file of a server, named by its title', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        if (request.uri.path == '/1') {
          request.response.add(_srt(_fir));
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        request.response.close();
      });
      final copies = SubtitleCopies();
      try {
        final base = 'http://127.0.0.1:${server.port}';
        final copy = await copies.readable('$base/1', title: 'a/b.srt');
        expect(copy, endsWith('a_b.srt'));
        expect(File(copy).readAsStringSync(), contains('Ёлки-палки'));
        expect(await copies.readable('$base/1'), '$base/1');
        expect(await copies.readable('$base/2.srt'), '$base/2.srt');
      } finally {
        await copies.clear();
        await server.close(force: true);
      }
    });
  });
}
