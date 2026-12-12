// SPDX-License-Identifier: MPL-2.0
//
// LIB-032: «Персональные подборки» — on by default, the switch in the
// «profile» group of Settings turns it off and the choice is kept.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  for (final (lang, title) in [
    ('en', 'Personal picks'),
    ('ru', 'Персональные подборки'),
    ('uk', 'Персональні добірки'),
  ]) {
    testWidgets('($lang) «Персональные подборки» switch', (t) async {
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      await s.setLocale(Locale(lang));
      expect(s.recommendationsEnabled.value, isTrue, reason: 'on by default');
      setSurface(t, const Size(1280, 900));
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 8);
      await openSettingsGroup(t, 'profile');
      const tile = ValueKey('settings-recommendations');
      await t.scrollUntilVisible(
        find.byKey(tile),
        200,
        scrollable: settingsContent(),
        maxScrolls: 40,
      );
      await settle(t, 2);
      const section = ValueKey('settings-section-recommendations');
      expect(
        find.descendant(of: find.byKey(section), matching: find.text(title)),
        findsWidgets,
      );

      await t.tap(find.byKey(tile));
      await settle(t, 4);
      expect(s.recommendationsEnabled.value, isFalse);
      expect(prefs.values[Preferences.recommendationsEnabled], 'false');

      await t.tap(find.byKey(tile));
      await settle(t, 4);
      expect(s.recommendationsEnabled.value, isTrue);
      expect(
        prefs.values.containsKey(Preferences.recommendationsEnabled),
        isFalse,
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  test('the choice is read back on start', () async {
    final prefs = MemoryPreferences()
      ..values[Preferences.recommendationsEnabled] = 'false';
    final s = await demoServices(preferences: prefs);
    expect(s.recommendationsEnabled.value, isFalse);
  });
}
