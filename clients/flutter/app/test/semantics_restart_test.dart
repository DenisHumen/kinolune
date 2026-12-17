// SPDX-License-Identifier: MPL-2.0
//
// BUG-200: a new tag takes the semantics away for one frame and brings them
// back, so the engine never sees a node that moved.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/semantics_restart.dart';

void main() {
  testWidgets('a new tag restarts the semantics, the state stays', (t) async {
    final handle = t.ensureSemantics();
    Widget app(bool tv) => Directionality(
      textDirection: TextDirection.ltr,
      child: SemanticsRestart(tag: tv, child: const Text('Films')),
    );
    final films = find.semantics.byLabel('Films');
    await t.pumpWidget(app(false));
    expect(films, findsOne);
    await t.pumpWidget(app(true));
    expect(films, findsNothing, reason: 'the old nodes go');
    expect(find.text('Films'), findsOneWidget);
    await t.pump();
    expect(films, findsOne, reason: 'and come as new ones');
    await t.pumpWidget(app(true));
    expect(films, findsOne, reason: 'nothing to restart');
    handle.dispose();
  });
}
