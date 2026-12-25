// SPDX-License-Identifier: MPL-2.0
//
// MUS-011: the switch of the own music engine in «Экспериментальные
// функции». The engine itself: `packages/pa_player/test/`.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/experimental_settings.dart';
import 'package:kinolune/services/own_music_engine.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));
final toggle = find.byKey(const ValueKey('settings-experimental-own-audio'));

void main() {
  testWidgets(
    'off at first; the choice is kept on this device',
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
    (t) async {
      setSurface(t, const Size(1280, 800));
      final prefs = MemoryPreferences()
        ..values[Preferences.profilesPickerOnStart] = 'false';
      final s = await demoServices(preferences: prefs);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s));
      await settle(t);
      expect(s.ownMusicEngine.enabled.value, isFalse);
      expect(ExperimentalSettingsSection.offered(s), isTrue);
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const Scaffold(body: ExperimentalSettingsSection()),
            ),
          );
      await settle(t);
      expect(find.text(ru.settingsExperimentalOwnAudio), findsOneWidget);
      await t.tap(toggle);
      await settle(t);
      expect(s.ownMusicEngine.enabled.value, isTrue);
      expect(prefs.values[Preferences.experimentalOwnAudio], 'true');

      final again = OwnMusicEngine(prefs);
      await again.load();
      expect(again.enabled.value, isTrue);

      await t.tap(toggle);
      await settle(t);
      expect(prefs.values[Preferences.experimentalOwnAudio], isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 30));
    },
  );

  test('only the music of iPhone, iPad and Mac gets the switch', () async {
    final present = FakePlayerEngine();
    final own = OwnMusicEngine(MemoryPreferences());
    addTearDown(own.dispose);
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final factory = own.engineFactory(({bool video = true}) => present);

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(OwnMusicEngine.available, isFalse);
    expect(factory(video: false), same(present));

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(factory(), same(present));
    final music = factory(video: false);
    expect(music, isA<MusicEngineSwitch>());
    // Off: the present engine plays.
    await music.open(['/a.flac']);
    expect(present.calls, contains('open:1:0:0:true'));
    await music.dispose();
  });

  test('a choice from another platform does not turn it on', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final own = OwnMusicEngine(
      MemoryPreferences()..values[Preferences.experimentalOwnAudio] = 'true',
    );
    addTearDown(own.dispose);
    await own.load();
    expect(own.enabled.value, isFalse);
  });
}
