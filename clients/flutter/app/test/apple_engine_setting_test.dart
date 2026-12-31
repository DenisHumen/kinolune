// SPDX-License-Identifier: MPL-2.0
//
// PLAY-APL-014: the switch of our own Apple engine. It is there only in a
// build that has the engine, off at first, and moves films alone.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/screens/experimental_settings.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

void main() {
  const channel = MethodChannel(AppleEngine.channelName);
  const key = ValueKey('settings-experimental-apple-engine');

  /// Whether the native side is in the build. Without it the handler answers
  /// as the system does; with no handler at all the call would wait forever.
  Future<void> native(WidgetTester t, {required bool there}) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => there
          ? (call.method == 'probe' ? true : null)
          : throw MissingPluginException(),
    );
    await AppleEngine.probe(supported: true);
  }

  Future<AppServices> open(WidgetTester t, MemoryPreferences prefs) async {
    prefs.values[Preferences.profilesPickerOnStart] = 'false';
    final s = await demoServices(
      preferences: prefs,
      engineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await t.pumpWidget(testApp(s));
    await settle(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: ExperimentalSettingsSection()),
      ),
    );
    await settle(t);
    return s;
  }

  Future<void> end(WidgetTester t) async {
    await native(t, there: false);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  }

  testWidgets('no engine in the build: no switch, the usual engine', (t) async {
    await native(t, there: false);
    final prefs = MemoryPreferences()..values[Preferences.appleEngine] = 'true';
    final s = await open(t, prefs);
    expect(find.byKey(key), findsNothing);
    expect(s.filmEngineFactory!(), isA<FakePlayerEngine>());
    await end(t);
  });

  testWidgets('off at first; on: films only, and it is remembered', (t) async {
    await native(t, there: true);
    final prefs = MemoryPreferences();
    final s = await open(t, prefs);
    expect(s.appleEngine.value, isFalse);
    expect(s.filmEngineFactory!(), isA<FakePlayerEngine>());
    await t.tap(find.byKey(key));
    await settle(t);
    expect(prefs.values[Preferences.appleEngine], 'true');
    final film = s.filmEngineFactory!();
    expect(film, isA<AppleEngine>());
    await film.dispose();
    expect(s.playerEngineFactory!(), isA<FakePlayerEngine>());
    await t.tap(find.byKey(key));
    await settle(t);
    expect(prefs.values[Preferences.appleEngine], isNull);
    await end(t);
  });

  for (final there in [true, false]) {
    testWidgets('BUG-350: in Settings without achievements: $there', (t) async {
      setSurface(t, const Size(1280, 900));
      await native(t, there: there);
      final s = await demoServices(
        preferences: MemoryPreferences()
          ..values[Preferences.profilesPickerOnStart] = 'false',
        engineFactory: ({bool video = true}) => FakePlayerEngine(),
      );
      expect(s.achievements.available, isFalse);
      await t.pumpWidget(testApp(s));
      await settle(t);
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: SettingsScreen()),
            ),
          );
      await settle(t);
      await openSettingsGroup(t, 'about');
      await openAdvancedSettings(t);
      // Store builds have no unfinished features (PKG-013).
      expect(
        await revealInSettings(t, find.byKey(key)),
        there && AppFlavor.isFull,
      );
      expect(
        find.byKey(const ValueKey('settings-experimental-achievements')),
        findsNothing,
      );
      await end(t);
    });
  }
}
