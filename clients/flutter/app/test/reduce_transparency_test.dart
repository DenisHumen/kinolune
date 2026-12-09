// SPDX-License-Identifier: MPL-2.0
//
// DSN-030: «Уменьшить прозрачность» in Settings → Interface reaches the
// PaGlassSettings over every screen (app.dart): the glass turns opaque at
// once, the choice is kept, and the system high-contrast flag turns it
// opaque without the switch.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassMode, PaGlassSettings, PaPerformanceProfile;

import 'support/test_app.dart';

const _tile = ValueKey('settings-reduce-transparency');

/// The glass settings the app gives the screens under [f].
PaGlassSettings _glass(WidgetTester t, Finder f) =>
    PaGlassSettings.maybeOf(t.element(f))!;

PaGlassMode _mode(WidgetTester t, Finder f) =>
    PaGlassSettings.modeOf(t.element(f));

void main() {
  for (final (lang, title) in [
    ('en', 'Reduce transparency'),
    ('ru', 'Уменьшить прозрачность'),
    ('uk', 'Зменшити прозорість'),
  ]) {
    testWidgets('desktop ($lang): the switch reaches PaGlassSettings', (
      t,
    ) async {
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      await s.setLocale(Locale(lang));
      expect(s.reduceTransparency.value, isFalse, reason: 'off by default');
      setSurface(t, const Size(1440, 900));
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      await t.scrollUntilVisible(
        find.byKey(_tile),
        200,
        scrollable: settingsContent(),
        maxScrolls: 60,
      );
      await settle(t, 2);
      expect(find.text(title), findsWidgets);

      final tile = find.byKey(_tile);
      expect(_glass(t, tile).reduceTransparency, isFalse);
      expect(_mode(t, tile), PaGlassMode.glass);

      await t.tap(tile);
      await settle(t, 3);
      expect(s.reduceTransparency.value, isTrue);
      expect(prefs.values[Preferences.reduceTransparency], 'true');
      expect(_glass(t, tile).reduceTransparency, isTrue);
      expect(_mode(t, tile), PaGlassMode.opaque, reason: 'glass is opaque');
      // The app's device profile is untouched.
      expect(_glass(t, tile).performance, PaPerformanceProfile.full);

      // Kept after a restart.
      final again = await demoServices(preferences: prefs);
      expect(again.reduceTransparency.value, isTrue, reason: 'kept');

      await t.tap(tile);
      await settle(t, 3);
      expect(s.reduceTransparency.value, isFalse);
      expect(prefs.values[Preferences.reduceTransparency], isNull);
      expect(_mode(t, tile), PaGlassMode.glass);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('phone: every screen follows the setting (Home)', (t) async {
    final s = await demoServices();
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t, 8);
    final home = find.byType(AppShell);
    expect(_mode(t, home), PaGlassMode.glass);
    await s.setReduceTransparency(true);
    await settle(t, 2);
    expect(_mode(t, home), PaGlassMode.opaque);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('system high contrast: opaque without the switch', (t) async {
    final s = await demoServices();
    setSurface(t, const Size(1440, 900));
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.pumpWidget(testApp(s));
    await settle(t, 8);
    final shell = find.byType(AppShell);
    expect(_glass(t, shell).reduceTransparency, isFalse);
    expect(_mode(t, shell), PaGlassMode.opaque);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
