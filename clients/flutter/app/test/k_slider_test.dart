// SPDX-License-Identifier: MPL-2.0
//
// BUG-146: the app's slider: drag, tap, keys and what a screen reader gets.
// Material's Slider must not come back: on Windows a page with it is
// missing from the accessibility tree.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/k_slider.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late double value;
  late List<double> ended;

  Future<void> pump(
    WidgetTester t, {
    int? divisions,
    bool enabled = true,
  }) async {
    value = 50;
    ended = [];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 220, // 200 px between the ends of the track
              child: StatefulBuilder(
                builder: (context, set) => KSlider(
                  value: value,
                  max: 100,
                  divisions: divisions,
                  semanticLabel: 'Volume',
                  onChanged: enabled ? (v) => set(() => value = v) : null,
                  onChangeEnd: ended.add,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('a tap and a drag, the end reported once', (t) async {
    await pump(t);
    final box = t.getRect(find.byType(KSlider));
    await t.tapAt(Offset(box.left + 10 + 150, box.center.dy));
    await t.pump();
    expect(value, closeTo(75, .5));
    expect(ended, hasLength(1));

    ended.clear();
    final g = await t.startGesture(Offset(box.left + 10 + 150, box.center.dy));
    await g.moveBy(const Offset(-40, 0));
    await g.moveBy(const Offset(-400, 0));
    await t.pump();
    expect(value, 0);
    expect(ended, isEmpty);
    await g.up();
    await t.pump();
    expect(ended, [0]);
  });

  testWidgets('Left and Right change the value, Up and Down leave', (t) async {
    await pump(t, divisions: 10);
    await t.tap(find.byType(KSlider));
    await t.pump();
    expect(value, 50);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(value, 60);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump();
    expect(value, 50);
  });

  testWidgets('a screen reader: label, value, increase, decrease', (t) async {
    final handle = t.ensureSemantics();
    await pump(t, divisions: 10);
    final node = t.getSemantics(find.byType(KSlider));
    expect(node.label, 'Volume');
    expect(node.value, '50 %');
    expect(node.increasedValue, '60 %');
    t.semantics.increase(find.semantics.byLabel('Volume'));
    await t.pump();
    expect(value, 60);
    expect(ended, [60]);
    handle.dispose();
  });

  testWidgets('disabled: nothing moves', (t) async {
    await pump(t, enabled: false);
    await t.tap(find.byType(KSlider), warnIfMissed: false);
    await t.pump();
    expect(value, 50);
    expect(ended, isEmpty);
  });

  test('no Material Slider in the app', () {
    final used = RegExp(r'(?<![\w.])(Range)?Slider(\.adaptive)?\(');
    final found = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart'))
          if (used.hasMatch(f.readAsStringSync())) f.path,
    ];
    expect(found, isEmpty, reason: 'use KSlider (BUG-146)');
  });
}
