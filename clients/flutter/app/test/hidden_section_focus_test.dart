// SPDX-License-Identifier: MPL-2.0
//
// BUG-170: typing on a computer starts the search of the Movies or TV Shows
// tab (UI-070). The shell keeps every section alive, each with its own
// navigator, so the keys typed on Home (or in a dialog over the shell) went
// into the search field of the hidden Movies tab, which took the keyboard
// focus; Movies came back filtered to nothing (live Linux run 2026-12-17).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _desktop = Size(1280, 800);

Finder _searchField() => find.descendant(
  of: find.byKey(const ValueKey('library-tab-search')),
  matching: find.byType(EditableText),
);

/// Empty while the field is folded into its sign.
String _searchText(WidgetTester t) {
  final field = _searchField().hitTestable(at: Alignment.center);
  return field.evaluate().isEmpty
      ? ''
      : t.widget<EditableText>(field).controller.text;
}

AppShellState _shell(WidgetTester t) =>
    t.state<AppShellState>(find.byType(AppShell));

void main() {
  testWidgets('BUG-170: keys typed on Home stay out of the Movies search', (
    t,
  ) async {
    setSurface(t, _desktop);
    await t.pumpWidget(testApp(await demoServices(), section: Section.movies));
    await settle(t);
    // UI-070 still works on the tab itself.
    await t.sendKeyEvent(LogicalKeyboardKey.keyH);
    await settle(t);
    expect(_searchText(t), 'h');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(_searchText(t), isEmpty);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();

    _shell(t).select(Section.home);
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await settle(t);

    _shell(t).select(Section.movies);
    await settle(t);
    expect(_searchText(t), isEmpty);
    expect(find.text('14 titles'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('BUG-170: keys typed in a dialog over Movies stay in it', (
    t,
  ) async {
    setSurface(t, _desktop);
    await t.pumpWidget(testApp(await demoServices(), section: Section.movies));
    await settle(t);

    final context = t.element(find.byType(AppShell));
    showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (_) => const AlertDialog(content: Text('Dialog')),
    );
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await settle(t);
    Navigator.of(context, rootNavigator: true).pop();
    await settle(t);

    expect(_searchText(t), isEmpty);
    expect(find.text('14 titles'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
