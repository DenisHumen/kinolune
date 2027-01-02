// SPDX-License-Identifier: MPL-2.0
//
// BUG-820: a page under another one reads its data to the end: what wants the
// focus there does not take it from the page on top, and has it when the page
// is back.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:kinolune/widgets/liquid_tabs.dart';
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

  for (final over in ['window', 'page']) {
    testWidgets('BUG-821: nor a section under a $over of the whole app', (
      t,
    ) async {
      setSurface(t, const Size(960, 540), dpr: 2);
      final s = await demoServices();
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      final read = ValueNotifier(false);
      addTearDown(read.dispose);
      final first = FocusNode(debugLabel: 'first');
      addTearDown(first.dispose);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      final root = Navigator.of(t.element(find.byType(AppShell)));
      unawaited(
        shell
            .navigatorOf(shell.section)!
            .push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: ValueListenableBuilder(
                    valueListenable: read,
                    builder: (_, done, _) => done
                        ? Center(
                            child: KButton(
                              focusNode: first,
                              autofocus: true,
                              label: 'first',
                              onPressed: () {},
                            ),
                          )
                        : const SizedBox.expand(),
                  ),
                ),
              ),
            ),
      );
      await settle(t, 8);

      final top = FocusNode(debugLabel: 'top');
      addTearDown(top.dispose);
      Widget button(BuildContext _) => Center(
        child: KButton(
          focusNode: top,
          autofocus: true,
          label: 'top',
          onPressed: () {},
        ),
      );
      unawaited(
        over == 'window'
            ? showKDialog<void>(
                context: t.element(find.byType(AppShell)),
                builder: button,
              )
            : root.push(
                MaterialPageRoute<void>(
                  builder: (c) => Scaffold(body: button(c)),
                ),
              ),
      );
      await settle(t, 8);
      expect(top.hasPrimaryFocus, isTrue);
      read.value = true;
      await settle(t, 8);
      expect(top.hasPrimaryFocus, isTrue, reason: 'the $over is on top');

      root.pop();
      await settle(t, 12);
      expect(first.hasPrimaryFocus, isTrue, reason: 'its turn');
    });
  }

  testWidgets('BUG-821: down comes to the answer that is chosen', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    final above = FocusNode(debugLabel: 'above');
    addTearDown(above.dispose);
    var value = 0;
    unawaited(
      showKForm<void>(
        context: t.element(find.byType(AppShell)),
        builder: (_) => StatefulBuilder(
          builder: (_, set) => FormWindow(
            title: 'Lock',
            main: FormAction(
              key: const ValueKey('save'),
              icon: Icons.check_rounded,
              label: 'Save',
              onPressed: () {},
            ),
            children: [
              KButton(focusNode: above, label: 'above', onPressed: () {}),
              FormChoices<int>(
                label: 'Which',
                value: value,
                keyOf: (v) => ValueKey('answer-$v'),
                options: const {0: 'None', 1: 'PIN', 2: 'Password'},
                onChanged: (v) => set(() => value = v),
              ),
            ],
          ),
        ),
      ),
    );
    await settle(t, 8);
    bool on(int v) => Focus.of(
      t.element(
        find.descendant(
          of: find.byKey(ValueKey('answer-$v')),
          matching: find.byType(Text),
        ),
      ),
    ).hasPrimaryFocus;
    above.requestFocus();
    await settle(t, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 2);
    expect(on(0), isTrue);
    // Inside the row the arrows go one by one.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 2);
    expect(on(1), isTrue);
    // From «Save» the answers are next, the chosen one first.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 2);
    expect(on(1), isFalse);
    expect(above.hasPrimaryFocus, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(on(0), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(above.hasPrimaryFocus, isTrue);
    // The name of the row is not read as a part of what is over it.
    expect(find.bySemanticsLabel('above'), findsOneWidget);
    expect(find.bySemanticsLabel('Which'), findsOneWidget);
  });

  testWidgets('BUG-825: up from the far end of a grid comes to the tabs', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    final nodes = [
      for (final n in ['over', 'near', 'chosen', 'far'])
        FocusNode(debugLabel: n),
    ];
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });
    final [over, near, chosen, far] = nodes;
    final shell = t.state<AppShellState>(find.byType(AppShell));
    Widget right(FocusNode n, String label) => Align(
      alignment: Alignment.centerRight,
      child: KButton(focusNode: n, label: label, onPressed: () {}),
    );
    unawaited(
      shell
          .navigatorOf(shell.section)!
          .push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: ListView(
                  padding: const EdgeInsets.fromLTRB(40, 90, 40, 40),
                  children: [
                    right(over, 'over'),
                    const SizedBox(height: 20),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: LiquidTabs(
                        children: [
                          LiquidTab(
                            label: 'One',
                            selected: true,
                            focusNode: chosen,
                            onTap: () {},
                          ),
                          LiquidTab(
                            label: 'Two',
                            selected: false,
                            focusNode: near,
                            onTap: () {},
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    right(far, 'far'),
                  ],
                ),
              ),
            ),
          ),
    );
    await settle(t, 8);
    far.requestFocus();
    await settle(t, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(t, 2);
    expect(far.hasPrimaryFocus, isTrue, reason: 'not askew up to the tabs');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(chosen.hasPrimaryFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(over.hasPrimaryFocus, isTrue);
  });
}
