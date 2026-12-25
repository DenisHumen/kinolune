// SPDX-License-Identifier: MPL-2.0
//
// LIB-032, DSN-018: «Персональные подборки» — on by default, the switch in
// the «profile» group of Settings turns it off and the choice is kept; how
// much is remembered, bringing back what was hidden, and clearing with a
// question first.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_for_you.dart';
import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _open(WidgetTester t, String tile) async {
  await openSettingsGroup(t, 'profile');
  await t.scrollUntilVisible(
    _key(tile),
    200,
    scrollable: settingsContent(),
    maxScrolls: 40,
  );
  await Scrollable.ensureVisible(t.element(_key(tile)), alignment: .5);
  await settle(t, 2);
}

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
      final own = Preferences.profileRecommendations('default');
      expect(prefs.values[own], 'false');

      await t.tap(find.byKey(tile));
      await settle(t, 4);
      expect(s.recommendationsEnabled.value, isTrue);
      expect(prefs.values[own], 'true');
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

  testWidgets('what is remembered, and forgetting it', (t) async {
    final library = ForYouLibrary()..hidden.addAll(['a', 'b', 'c']);
    final s = await demoServices(library: library);
    await s.setLocale(const Locale('ru'));
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    await _open(t, 'settings-recommendations-clear');
    expect(
      find.textContaining('42 просмотра с 3 октября 2026'),
      findsOneWidget,
    );
    expect(find.text('3 названия'), findsOneWidget);
    expect(find.textContaining('только на этом устройстве'), findsWidgets);

    await t.tap(_key('settings-recommendations-back'));
    await settle(t, 6);
    expect(library.calls, contains('back all'));
    expect(_key('settings-recommendations-hidden'), findsNothing);

    // The question first; «Отмена» forgets nothing.
    await t.tap(_key('settings-recommendations-clear'));
    await settle(t, 6);
    expect(_key('settings-recommendations-clear-dialog'), findsOneWidget);
    await t.tap(find.text('Отмена'));
    await settle(t, 6);
    expect(library.calls, isNot(contains('clear')));

    await t.tap(_key('settings-recommendations-clear'));
    await settle(t, 6);
    await t.tap(_key('settings-recommendations-clear-confirm'));
    await settle(t, 6);
    expect(library.calls, contains('clear'));
    expect(find.text('Пока ничего'), findsOneWidget);
    expect(find.text('История подборок очищена'), findsOneWidget);
    expect(s.forYou.row.items, isEmpty);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a failed clearing says so', (t) async {
    final library = ForYouLibrary();
    final s = await demoServices(library: library);
    await s.setLocale(const Locale('en'));
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    await _open(t, 'settings-recommendations-clear');
    library.fail = true;
    await t.tap(_key('settings-recommendations-clear'));
    await settle(t, 6);
    await t.tap(_key('settings-recommendations-clear-confirm'));
    await settle(t, 6);
    expect(find.text('That did not work. Try again.'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a choice that cannot be kept says so', (t) async {
    final prefs = _FullDisk();
    final s = await demoServices(library: ForYouLibrary(), preferences: prefs);
    await s.setLocale(const Locale('ru'));
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    await _open(t, 'settings-recommendations');
    prefs.full = true;
    await t.tap(_key('settings-recommendations'));
    await settle(t, 6);
    expect(find.text('Не получилось. Попробуйте ещё раз.'), findsOneWidget);
    expect(s.recommendationsEnabled.value, isFalse);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

class _FullDisk extends MemoryPreferences {
  bool full = false;

  @override
  Future<void> write(String key, String? value) =>
      full ? Future.error(StateError('full')) : super.write(key, value);
}
