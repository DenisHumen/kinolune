// SPDX-License-Identifier: MPL-2.0
//
// DSN-030, DSN-031: «Уменьшить прозрачность» in Settings → Interface reaches
// the PaGlassSettings over every screen (app.dart): «Как в системе» (default)
// follows the system flag from the runner (here a fake channel), live;
// «Вкл» / «Выкл» override it; the choice is kept, DSN-030's old «on» stays
// on; the system high-contrast flag turns the glass opaque regardless.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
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

/// A fake runner on its own channel: `get` answers [flag]; [flip] sends
/// `changed` as the runner does when the system setting changes.
class _FakeRunner {
  _FakeRunner(this.flag);

  static const channel = MethodChannel('test/transparency');

  bool flag;
  int gets = 0;

  void install(WidgetTester t) {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method != 'get') throw MissingPluginException();
      gets++;
      return flag;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
  }

  Future<void> flip(WidgetTester t, bool value) async {
    flag = value;
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('changed', value),
      ),
      (_) {},
    );
  }

  SystemTransparency system() =>
      SystemTransparency(channel: channel, supported: true);
}

Future<void> _pick(WidgetTester t, int option) async {
  await t.tap(find.byKey(_tile));
  await settle(t, 3);
  await t.tap(find.byKey(ValueKey('settings-reduce-transparency-$option')));
  await settle(t, 3);
}

void main() {
  test('stored values: old «on» stays on, the rest is «as in system»', () {
    expect(
      ReduceTransparencyMode.fromPreference('true'),
      ReduceTransparencyMode.on,
    );
    expect(
      ReduceTransparencyMode.fromPreference(null),
      ReduceTransparencyMode.system,
    );
    expect(
      ReduceTransparencyMode.fromPreference('false'),
      ReduceTransparencyMode.system,
    );
    expect(
      ReduceTransparencyMode.fromPreference('off'),
      ReduceTransparencyMode.off,
    );
    for (final m in ReduceTransparencyMode.values) {
      expect(ReduceTransparencyMode.fromPreference(m.preference), m);
    }
    expect(ReduceTransparencyMode.system.preference, isNull);
  });

  testWidgets('migration: DSN-030 «on» is «Вкл», nothing is «Как в системе»', (
    t,
  ) async {
    final old = MemoryPreferences()
      ..values[Preferences.reduceTransparency] = 'true';
    final on = await demoServices(preferences: old);
    expect(on.reduceTransparencyMode.value, ReduceTransparencyMode.on);
    expect(on.reduceTransparency.value, isTrue);

    final fresh = await demoServices();
    expect(fresh.reduceTransparencyMode.value, ReduceTransparencyMode.system);
    expect(fresh.reduceTransparency.value, isFalse, reason: 'no flag here');
  });

  for (final (lang, title, system, on, off) in [
    ('en', 'Reduce transparency', 'As in the system', 'On', 'Off'),
    ('ru', 'Уменьшить прозрачность', 'Как в системе', 'Включено', 'Выключено'),
    ('uk', 'Зменшити прозорість', 'Як у системі', 'Увімкнено', 'Вимкнено'),
  ]) {
    testWidgets('desktop ($lang): three values reach PaGlassSettings', (
      t,
    ) async {
      final runner = _FakeRunner(false)..install(t);
      final prefs = MemoryPreferences();
      final s = await demoServices(
        preferences: prefs,
        systemTransparency: runner.system(),
      );
      await s.setLocale(Locale(lang));
      expect(s.reduceTransparencyMode.value, ReduceTransparencyMode.system);
      expect(runner.gets, 1, reason: 'the flag is read at start');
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
      expect(
        find.descendant(of: tile, matching: find.text(system)),
        findsOneWidget,
      );
      expect(_glass(t, tile).reduceTransparency, isFalse);
      expect(_mode(t, tile), PaGlassMode.glass);

      // «Вкл» while the system has the flag off.
      await t.tap(tile);
      await settle(t, 3);
      for (final label in [system, on, off]) {
        expect(find.text(label), findsWidgets);
      }
      await t.tap(find.byKey(const ValueKey('settings-reduce-transparency-1')));
      await settle(t, 3);
      expect(s.reduceTransparencyMode.value, ReduceTransparencyMode.on);
      expect(prefs.values[Preferences.reduceTransparency], 'true');
      expect(_glass(t, tile).reduceTransparency, isTrue);
      expect(_mode(t, tile), PaGlassMode.opaque, reason: 'glass is opaque');
      expect(
        find.descendant(of: tile, matching: find.text(on)),
        findsOneWidget,
      );
      // The app's device profile is untouched.
      expect(_glass(t, tile).performance, PaPerformanceProfile.full);

      // «Выкл» while the system asks for less transparency.
      await runner.flip(t, true);
      await _pick(t, 2);
      expect(s.reduceTransparencyMode.value, ReduceTransparencyMode.off);
      expect(prefs.values[Preferences.reduceTransparency], 'off');
      expect(_mode(t, tile), PaGlassMode.glass, reason: '«Выкл» wins');

      // Kept after a restart.
      final again = await demoServices(preferences: prefs);
      expect(again.reduceTransparencyMode.value, ReduceTransparencyMode.off);

      // Back to «Как в системе»: the system flag (on now) is in effect.
      await _pick(t, 0);
      expect(s.reduceTransparencyMode.value, ReduceTransparencyMode.system);
      expect(prefs.values[Preferences.reduceTransparency], isNull);
      expect(_mode(t, tile), PaGlassMode.opaque);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('«Как в системе»: the system flag changes the glass live', (
    t,
  ) async {
    final runner = _FakeRunner(true)..install(t);
    final s = await demoServices(systemTransparency: runner.system());
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t, 8);
    final home = find.byType(AppShell);
    expect(s.reduceTransparency.value, isTrue, reason: 'read at start');
    expect(_mode(t, home), PaGlassMode.opaque);

    await runner.flip(t, false);
    await settle(t, 2);
    expect(_mode(t, home), PaGlassMode.glass, reason: 'without a restart');

    await runner.flip(t, true);
    await settle(t, 2);
    expect(_mode(t, home), PaGlassMode.opaque);

    // «Вкл» / «Выкл» ignore the flag; «Как в системе» picks it up again.
    await s.setReduceTransparencyMode(ReduceTransparencyMode.off);
    await settle(t, 2);
    expect(_mode(t, home), PaGlassMode.glass);
    await runner.flip(t, false);
    await s.setReduceTransparencyMode(ReduceTransparencyMode.on);
    await settle(t, 2);
    expect(_mode(t, home), PaGlassMode.opaque);
    await s.setReduceTransparencyMode(ReduceTransparencyMode.system);
    await settle(t, 2);
    expect(_mode(t, home), PaGlassMode.glass);
    expect(runner.gets, 1, reason: 'changes come from the runner');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('Android / Linux: no flag, «Как в системе» is off', (t) async {
    final runner = _FakeRunner(true)..install(t);
    final s = await demoServices(
      systemTransparency: SystemTransparency(
        channel: _FakeRunner.channel,
        supported: false,
      ),
    );
    expect(runner.gets, 0, reason: 'nothing to ask');
    expect(s.reduceTransparencyMode.value, ReduceTransparencyMode.system);
    expect(s.reduceTransparency.value, isFalse);
  });

  testWidgets('a runner without the channel: «Как в системе» is off', (
    t,
  ) async {
    // An older runner: the channel has no handler.
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _FakeRunner.channel,
      (_) async => throw MissingPluginException(),
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _FakeRunner.channel,
        null,
      ),
    );
    final s = await demoServices(
      systemTransparency: _FakeRunner(true).system(),
    );
    expect(s.reduceTransparency.value, isFalse);
  });

  testWidgets('system high contrast: opaque without the setting', (t) async {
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
