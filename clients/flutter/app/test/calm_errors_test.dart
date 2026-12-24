// SPDX-License-Identifier: MPL-2.0
//
// DSN-042: errors are calm (CalmErrorText, palette status roles); the red
// of `colorScheme.error` is only for destructive buttons («Удалить»), set
// through a button's `styleFrom`.

import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/calm_error.dart';
import 'package:material_ui/material_ui.dart';

final _red = RegExp(r'colorScheme\.error\b(?!Container)');

void main() {
  test('colorScheme.error only on destructive buttons', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!_red.hasMatch(lines[i]) || lines[i].trimLeft().startsWith('//')) {
          continue;
        }
        final near = lines.sublist(i < 2 ? 0 : i - 2, i + 1).join('\n');
        if (!near.contains('styleFrom(')) bad.add('${f.path}:${i + 1}');
      }
    }
    expect(bad, isEmpty, reason: 'use CalmErrorText or KColors.status*');
  });

  testWidgets('CalmErrorText: the words in the text colour, a mark', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: CalmErrorText('Could not connect', textKey: ValueKey('e')),
      ),
    );
    final text = t.widget<Text>(find.byKey(const ValueKey('e')));
    expect(text.data, 'Could not connect');
    expect(text.style?.color, KColors.textSecondary);
    expect(find.byType(Icon), findsOneWidget);
  });

  // BUG-315: «Слишком много неверных попыток, подождите 0:30» lost its end.
  testWidgets('a long field error is wrapped, not cut', (t) async {
    const error = 'Too many wrong attempts, wait 0:30 before you try again';
    await t.pumpWidget(
      MaterialApp(
        theme: buildKinoluneTheme(FormFactor.desktop),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              child: TextField(
                decoration: InputDecoration(
                  labelText: 'Password',
                  errorText: error,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final text = t.renderObject<RenderParagraph>(find.text(error));
    expect(text.didExceedMaxLines, isFalse);
    expect(t.takeException(), isNull);
  });
}
