// SPDX-License-Identifier: MPL-2.0
//
// BUG-178: a snack bar with an action stays until it is pressed unless
// `persist: false` is given (a Flutter default). It then covers the bottom
// of every page and offers to undo what is long gone.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every snack bar with an action goes away by itself', () {
    final forgotten = <String>[];
    for (final dir in ['lib', '../packages/pa_player/lib']) {
      for (final f in Directory(dir).listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        // Dresses the message of a screen and passes its `persist` on
        // (test/glass_parts_test.dart).
        if (f.path.endsWith('k_message.dart')) continue;
        final code = f.readAsStringSync();
        for (final m in RegExp(r'\bSnackBar\(').allMatches(code)) {
          final call = _call(code, m.end);
          if (RegExp(r'\baction:').hasMatch(call) &&
              !call.contains('persist: false')) {
            final line = '\n'.allMatches(code.substring(0, m.start)).length + 1;
            forgotten.add('${f.path}:$line');
          }
        }
      }
    }
    expect(forgotten, isEmpty);
  });
}

/// The arguments of the call whose `(` ends at [from].
String _call(String code, int from) {
  var depth = 1;
  for (var i = from; i < code.length; i++) {
    if (code[i] == '(') depth++;
    if (code[i] == ')' && --depth == 0) return code.substring(from, i);
  }
  return code.substring(from);
}
