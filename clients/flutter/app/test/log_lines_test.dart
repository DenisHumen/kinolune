// SPDX-License-Identifier: MPL-2.0
//
// BUG-400: `debugPrint` goes into the diagnostics log, which the user may
// attach to a public issue. The core cuts paths out of it, but a title looks
// like any other words: no line of ours may write one.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart' show ExternalSubtitle, PlayRequest;

/// The arguments of every `debugPrint(…)` in [code].
Iterable<String> _logCalls(String code) sync* {
  for (final m in RegExp(r'\bdebugPrint\(').allMatches(code)) {
    var depth = 1;
    var i = m.end;
    while (depth > 0 && i < code.length) {
      final c = code[i++];
      if (c == '(') depth++;
      if (c == ')') depth--;
    }
    yield code.substring(m.end, i - 1);
  }
}

void main() {
  test('no log line writes a title', () {
    final title = RegExp(
      r'\$\{[^}]*\b(title|originalTitle|displayTitle|artist|album|outsideName)\b[^}]*\}'
      r'|\$(title|artist|album|fileName)\b',
    );
    var seen = 0;
    final roots = [
      Directory('lib'),
      for (final p in Directory('../packages').listSync())
        if (Directory('${p.path}/lib').existsSync()) Directory('${p.path}/lib'),
    ];
    for (final root in roots) {
      for (final f in root.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        for (final call in _logCalls(f.readAsStringSync())) {
          seen++;
          expect(title.hasMatch(call), isFalse, reason: '${f.path}: $call');
        }
      }
    }
    expect(seen, greaterThan(300), reason: 'the calls are found');
  });

  test('what a line says instead', () {
    expect(
      const PlayRequest(
        uri: '/f/a.mkv',
        title: 'Secret',
        itemId: 't12',
      ).logName,
      't12',
    );
    expect(
      const PlayRequest(uri: '/f/a.mkv', title: 'Secret').logName,
      isNot(contains('Secret')),
    );
    expect(
      const ExternalSubtitle(
        uri: 'x',
        title: 'Secret.RU.srt',
        language: 'rus',
      ).logName,
      '(rus, srt)',
    );
    expect(
      const ExternalSubtitle(uri: 'x', title: 'Mr. Secret').logName,
      '(und)',
    );
  });
}
