// SPDX-License-Identifier: MPL-2.0
//
// DSN-010: docs/dev/components.md names real components. Every row «name |
// file» is looked up in the code, and the table of sizes is that of
// [KDensity]: the document cannot outlive what it tells about.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/theme/kinolune_theme.dart';

const _repo = '../../..';
const _doc = '$_repo/docs/dev/components.md';
const _roots = {
  'app/': 'lib/',
  'player/': '../packages/pa_player/lib/src/',
  'design/': '$_repo/design/flutter/pa_design/lib/src/',
};

/// `| `Name` | `app/file.dart` |` and «`Name`, `app/file.dart`» of a list.
final _named = RegExp(
  r'`(\w+)`(?: \||,) `((?:app|player|design)/[\w/]+\.dart)`',
);

void main() {
  final doc = File(_doc).readAsStringSync();

  test('every component of the document is in its file', () {
    final rows = _named.allMatches(doc).toList();
    expect(rows.length, greaterThan(100), reason: 'the tables are not read');
    final gone = <String>[];
    for (final m in rows) {
      final name = m[1]!, path = m[2]!;
      final root = _roots.entries.firstWhere((r) => path.startsWith(r.key));
      final file = File(root.value + path.substring(root.key.length));
      if (!file.existsSync()) {
        gone.add('$path: no such file ($name)');
        continue;
      }
      final declared = RegExp(
        '^(?:abstract |final |sealed |base )*'
        '(?:class|enum|mixin) $name\\b'
        '|^[\\w<>?]+ $name(?:<\\w+>)?\\(',
        multiLine: true,
      );
      if (!declared.hasMatch(file.readAsStringSync())) {
        gone.add('$path: no $name');
      }
    }
    expect(gone, isEmpty, reason: 'update docs/dev/components.md');
  });

  test('a row of a table names its file', () {
    // A component added without a file would never be looked up.
    final lost = [
      for (final line in doc.split('\n'))
        if (RegExp(r'^\| `\w+` \| `').hasMatch(line) && !_named.hasMatch(line))
          line,
    ];
    expect(lost, isEmpty);
  });

  test('the sizes are those of KDensity', () {
    final sizes = {
      'posterWidth': (KDensity d) => d.posterWidth,
      'landscapeWidth': (KDensity d) => d.landscapeWidth,
      'albumWidth': (KDensity d) => d.albumWidth,
      'gap': (KDensity d) => d.gap,
      'rowGap': (KDensity d) => d.rowGap,
      'pageInsets.left': (KDensity d) => d.pageInsets.left,
      'cardRadius': (KDensity d) => d.cardRadius,
      'panelRadius': (KDensity d) => d.panelRadius,
      'focusScalePoster': (KDensity d) => d.focusScalePoster,
      'focusScaleCard': (KDensity d) => d.focusScaleCard,
      'focusScaleButton': (KDensity d) => d.focusScaleButton,
      'type.display': (KDensity d) => d.type.display,
      'type.body': (KDensity d) => d.type.body,
      'type.caption': (KDensity d) => d.type.caption,
    };
    final table = doc.substring(
      doc.indexOf('<!-- sizes -->'),
      doc.indexOf('<!-- /sizes -->'),
    );
    final rows = RegExp(
      r'^\| `([\w.]+)`[^|]*\| ([\d.]+) \| ([\d.]+) \| ([\d.]+) \|$',
      multiLine: true,
    ).allMatches(table);
    expect({for (final r in rows) r[1]}, sizes.keys.toSet());
    for (final r in rows) {
      final of = sizes[r[1]]!;
      for (final (i, d) in [
        KDensity.phone,
        KDensity.desktop,
        KDensity.tv,
      ].indexed) {
        expect(
          of(d),
          moreOrLessEquals(double.parse(r[i + 2]!), epsilon: .01),
          reason: '${r[1]}, ${d.formFactor.name}',
        );
      }
    }
  });
}
