// SPDX-License-Identifier: MPL-2.0
//
// BUG-820: a page under another one reads its data to the end: what wants the
// focus there does not take it from the page on top, and has it when the page
// is back.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a page under another one does not take the focus', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    final read = ValueNotifier(false);
    addTearDown(read.dispose);
    final navigator = Navigator.of(t.element(find.byType(AppShell)));
    final nodes = {
      for (final n in ['empty', 'first', 'top']) n: FocusNode(debugLabel: n),
    };
    addTearDown(() {
      for (final n in nodes.values) {
        n.dispose();
      }
    });
    Widget button(String name) => KButton(
      key: ValueKey(name),
      focusNode: nodes[name],
      autofocus: true,
      label: name,
      onPressed: () {},
    );
    String? on() => FocusManager.instance.primaryFocus?.debugLabel;

    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ValueListenableBuilder(
              valueListenable: read,
              builder: (_, done, _) =>
                  Center(child: button(done ? 'first' : 'empty')),
            ),
          ),
        ),
      ),
    );
    await settle(t, 8);
    expect(on(), 'empty');

    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(body: Center(child: button('top'))),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(on(), 'top');
    // While the new page is still coming in, the one under it has its data.
    read.value = true;
    await settle(t, 8);
    expect(on(), 'top');

    navigator.pop();
    await settle(t, 8);
    expect(on(), 'first');
  });
}
