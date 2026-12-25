// SPDX-License-Identifier: MPL-2.0
//
// The interface language: Russian and Ukrainian strings on Home, the system
// locale followed until a manual choice, the saved choice restored on start,
// English for an unsupported system locale. Moved out of the layout suite
// (support/l10n_layout_screens.dart) when it was split per locale.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_layout_screens.dart';
import 'support/test_app.dart';

/// A sign of the bar at the top (DSN-053) by its name.
Finder _bar(String name) =>
    find.byWidgetPredicate((w) => w is Tooltip && w.message == name);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('Russian strings are shown', (tester) async {
    setSurface(tester, const Size(1280, 800));
    await tester.pumpWidget(testApp(await l10nServices(const Locale('ru'))));
    await settle(tester);
    expect(find.text('Продолжить просмотр'), findsOneWidget);
    await scrollHomeTo(tester, find.text('Недавно добавленные'));
    expect(find.text('Недавно добавленные'), findsOneWidget);
    expect(_bar('Настройки'), findsOneWidget);
  });

  testWidgets('Ukrainian strings are shown (UI-052)', (tester) async {
    setSurface(tester, const Size(1280, 800));
    await tester.pumpWidget(testApp(await l10nServices(const Locale('uk'))));
    await settle(tester);
    expect(find.text('Продовжити перегляд'), findsOneWidget);
    await scrollHomeTo(tester, find.text('Нещодавно додані'));
    expect(find.text('Нещодавно додані'), findsOneWidget);
    expect(_bar('Налаштування'), findsOneWidget);
  });

  testWidgets('language follows the system, then the manual choice', (
    tester,
  ) async {
    setSurface(tester, const Size(1280, 800));
    tester.platformDispatcher.localesTestValue = const [Locale('ru', 'RU')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final base = await demoServices();
    final prefs = MemoryPreferences();
    final services = AppServices(
      library: base.library,
      secureStore: base.secureStore,
      preferences: prefs,
    );
    await services.init();
    final lib = services.library as FakeLibrary;
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    // System locale ru-RU → Russian, metadata too (UI-024).
    expect(find.text('Настройки'), findsWidgets);
    expect(lib.metadataLanguage, 'ru-RU');
    // DSN-029: in the «interface» group of Settings.
    await openSettingsGroup(tester, 'interface');
    final row = find.byKey(const ValueKey('settings-language'));
    await showClear(tester, row);
    await settle(tester, 4);
    await tester.tap(row);
    await settle(tester, 6);
    await tester.tap(find.text('English'));
    await settle(tester, 4);
    expect(find.text('Settings'), findsWidgets);
    expect(prefs.values[Preferences.locale], 'en');
    expect(lib.metadataLanguage, 'en-US');
    // Back to the system language (UI-016: sections follow Language, so it
    // is not at the end of the scroll any more).
    await settle(tester, 6);
    await showClear(tester, row);
    await settle(tester, 4);
    await tester.tap(row);
    await settle(tester, 6);
    await tester.tap(find.text('System default'));
    await settle(tester, 4);
    expect(find.text('Настройки'), findsWidgets);
    expect(prefs.values.containsKey(Preferences.locale), isFalse);
    expect(lib.metadataLanguage, 'ru-RU');
  });

  testWidgets('saved language is restored on start', (tester) async {
    setSurface(tester, const Size(1280, 800));
    final base = await demoServices();
    final prefs = MemoryPreferences()..values[Preferences.locale] = 'ru';
    final services = AppServices(
      library: base.library,
      secureStore: base.secureStore,
      preferences: prefs,
    );
    await services.init();
    expect(services.locale.value, const Locale('ru'));
    await tester.pumpWidget(testApp(services));
    await settle(tester);
    expect(find.text('Продолжить просмотр'), findsOneWidget);
  });

  testWidgets('unsupported system locale falls back to English', (
    tester,
  ) async {
    setSurface(tester, const Size(1280, 800));
    tester.platformDispatcher.localesTestValue = const [Locale('de', 'DE')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(testApp(await demoServices()));
    await settle(tester);
    expect(find.text('Continue Watching'), findsOneWidget);
  });
}
