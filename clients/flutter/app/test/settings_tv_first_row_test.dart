// SPDX-License-Identifier: MPL-2.0
//
// BUG-829: a page of Settings opens on a TV at its first row, also when that
// row has buttons inside: in the tree they come before the row.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/settings_page.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the first row, not a button inside it', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    final row = FocusNode(debugLabel: 'row');
    addTearDown(row.dispose);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    unawaited(
      shell
          .navigatorOf(shell.section)!
          .push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsPage(
                title: 'Sources',
                children: [
                  SettingsTile(
                    focusNode: row,
                    icon: Icons.folder_outlined,
                    title: 'NAS',
                    onTap: () {},
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final i in [Icons.refresh, Icons.delete_outline])
                          IconButton(onPressed: () {}, icon: Icon(i)),
                      ],
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.add,
                    title: 'Add',
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
    );
    await settle(t, 10);
    expect(row.hasPrimaryFocus, isTrue);
  });
}
