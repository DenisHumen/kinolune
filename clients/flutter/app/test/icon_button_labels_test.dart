// SPDX-License-Identifier: MPL-2.0
//
// BUG-149: a button that is only an icon says nothing to a screen reader
// without a tooltip.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every IconButton of the app has a tooltip', () {
    final start = RegExp(r'(?<![\w.])IconButton(?:\.(?!styleFrom)\w+)?\(');
    final bare = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final s = f.readAsStringSync();
      for (final m in start.allMatches(s)) {
        var depth = 1, i = m.end;
        for (; depth > 0 && i < s.length; i++) {
          if (s[i] == '(') depth++;
          if (s[i] == ')') depth--;
        }
        if (!s.substring(m.start, i).contains('tooltip:')) {
          final line = '\n'.allMatches(s.substring(0, m.start)).length + 1;
          bare.add('${f.path}:$line');
        }
      }
    }
    expect(bare, isEmpty);
  });
}
