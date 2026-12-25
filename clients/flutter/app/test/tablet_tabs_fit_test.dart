// SPDX-License-Identifier: MPL-2.0
//
// BUG-174, DSN-053: on a 600–900 dp tablet and in a narrow window of a
// computer every section and every tool of the floating bar is in view, with
// long words and with every section there is.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final (lang, ff, width) in [
    for (final l in ['ru', 'uk', 'en']) ...[
      for (final w in [600.0, 700.0, 834.0, 1112.0]) (l, FormFactor.phone, w),
      for (final w in [600.0, 1024.0, 1440.0]) (l, FormFactor.desktop, w),
    ],
  ]) {
    testWidgets('$lang, ${ff.name}, $width dp', (t) async {
      setSurface(t, Size(width, 960));
      final s = await demoServices();
      s.locale.value = Locale(lang);
      await s.setShowTwitch(true);
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      Rect? before;
      for (final section in shell.menuSections) {
        final r = t.getRect(find.byKey(ValueKey('nav-${section.name}')));
        final name = section.name;
        expect(r.left, greaterThanOrEqualTo(0), reason: name);
        expect(r.right, lessThanOrEqualTo(width), reason: name);
        expect(r.width, greaterThanOrEqualTo(ff == FormFactor.phone ? 44 : 38));
        if (before != null) {
          expect(r.left, greaterThanOrEqualTo(before.right - .5), reason: name);
        }
        before = r;
      }
      expect(t.takeException(), isNull);
      if (lang == 'ru') {
        await capture(t, 'bug-174-${ff.name}-${width.toInt()}');
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
