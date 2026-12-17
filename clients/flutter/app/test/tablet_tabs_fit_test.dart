// SPDX-License-Identifier: MPL-2.0
//
// BUG-174: on a 600–700 dp tablet held upright every tab is in view.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final (lang, width) in [
    for (final l in ['ru', 'uk', 'en'])
      for (final w in [600.0, 700.0, 800.0, 900.0]) (l, w),
  ]) {
    testWidgets('$lang, $width dp', (t) async {
      setSurface(t, Size(width, 960));
      final s = await demoServices();
      s.locale.value = Locale(lang);
      await s.setShowTwitch(true);
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      final tabs = shell.menuSections.length - 1; // Settings is the avatar.
      final bar = t.getRect(find.byKey(const ValueKey('nav-top-glass')));
      for (var i = 0; i < tabs; i++) {
        final tab = t.getRect(find.byKey(ValueKey('nav-top-tab-$i')));
        expect(tab.left, greaterThanOrEqualTo(bar.left), reason: 'tab $i');
        expect(tab.right, lessThanOrEqualTo(bar.right + .5), reason: 'tab $i');
        expect(tab.width, greaterThanOrEqualTo(44), reason: 'tab $i');
      }
      if (lang == 'ru') await capture(t, 'bug-174-${width.toInt()}');
    });
  }
}
