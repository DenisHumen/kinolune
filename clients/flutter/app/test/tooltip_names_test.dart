// SPDX-License-Identifier: MPL-2.0
//
// BUG-171: an element with a tooltip and no label gets the tooltip for its
// name; one with a label keeps it.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/tooltip_names.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:material_ui/material_ui.dart';

class _Recorder implements ui.SemanticsUpdateBuilder {
  final labels = <String>[];
  final tooltips = <String>[];

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #updateNode) {
      labels.add(i.namedArguments[#label] as String);
      tooltips.add(i.namedArguments[#tooltip] as String);
    }
    return i.memberName == #build ? ui.SemanticsUpdateBuilder().build() : null;
  }
}

void main() {
  testWidgets('the tooltip is the name only where there is none', (t) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              IconButton(
                tooltip: 'Назад',
                onPressed: () {},
                icon: const Icon(Icons.arrow_back),
              ),
              Semantics(
                container: true,
                label: 'Оценка',
                tooltip: 'Пять звёзд',
                child: const SizedBox(width: 40, height: 40),
              ),
            ],
          ),
        ),
      ),
    );
    final seen = _Recorder();
    final names = TooltipNames(seen);
    void send(SemanticsNode n) {
      final d = n.getSemanticsData();
      Function.apply(names.updateNode, const [], {
        #id: n.id,
        #flags: d.flagsCollection,
        for (final k in const [
          #actions,
          #maxValueLength,
          #currentValueLength,
          #textSelectionBase,
          #textSelectionExtent,
          #platformViewId,
          #scrollChildren,
          #scrollIndex,
          #traversalParent,
        ])
          k: 0,
        for (final k in const [
          #scrollPosition,
          #scrollExtentMax,
          #scrollExtentMin,
        ])
          k: 0.0,
        #rect: n.rect,
        #label: d.label,
        #tooltip: d.tooltip,
        for (final k in const [
          #identifier,
          #value,
          #increasedValue,
          #decreasedValue,
          #hint,
          #minValue,
          #maxValue,
        ])
          k: '',
        for (final k in const [
          #labelAttributes,
          #valueAttributes,
          #increasedValueAttributes,
          #decreasedValueAttributes,
          #hintAttributes,
        ])
          k: const <ui.StringAttribute>[],
        #textDirection: TextDirection.ltr,
        #transform: Matrix4.identity().storage,
        #hitTestTransform: Matrix4.identity().storage,
        #childrenInTraversalOrder: Int32List(0),
        #childrenInHitTestOrder: Int32List(0),
        #additionalActions: Int32List(0),
        #controlsNodes: null,
        #inputType: ui.SemanticsInputType.none,
        #locale: null,
      });
    }

    send(t.getSemantics(find.byType(IconButton)));
    send(t.getSemantics(find.bySemanticsLabel('Оценка')));
    expect(seen.labels, ['Назад', 'Оценка']);
    expect(seen.tooltips, ['Назад', 'Пять звёзд']);
    semantics.dispose();
  });

  test('the example of a path is one of this system', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(folderExample(), startsWith('/Users/'));
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(folderExample(), startsWith(r'C:\'));
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(folderExample(), startsWith('/home/'));
  });
}
