// SPDX-License-Identifier: MPL-2.0
//
// DSN-036: «Палитра (сравнение)» in Settings → Interface → Appearance (only
// with the advanced settings) redraws the whole app in another palette at
// once, keeps the choice, and «по умолчанию» goes back to the default one.
// The default palette itself does not change.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/settings_group.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/watched_art.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaPalette;
import 'package:pa_player/pa_player.dart' as player show PaTokens;

import 'support/test_app.dart';

const _tile = ValueKey('settings-palette');

String _option(String palette) =>
    'settings-palette-${PaPalette.values.keys.toList().indexOf(palette)}';

void main() {
  tearDown(() => KColors.palette = KColors.defaultPalette);

  test('the default palette is still №12 «Бордо и графит»', () {
    expect(KColors.defaultPalette, PaPalette.bordeauxGraphite);
    expect(PaPalette.values.keys, contains('graphite-silver'));
  });

  for (final (lang, title, silver) in [
    ('en', 'Palette (comparison)', 'Graphite and silver'),
    ('ru', 'Палитра (сравнение)', 'Графит и серебро'),
    ('uk', 'Палітра (порівняння)', 'Графіт і срібло'),
  ]) {
    testWidgets('desktop ($lang): the row switches the palette of the app', (
      t,
    ) async {
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      await s.setLocale(Locale(lang));
      setSurface(t, const Size(1440, 900));
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      await settle(t, 2);
      expect(find.byKey(_tile), findsNothing, reason: 'hidden by default');

      // DSN-029: only «Дополнительно» of this group shows it.
      await s.setAdvancedSettings(SettingsGroup.playback, true);
      await settle(t, 2);
      expect(find.byKey(_tile), findsNothing, reason: 'another group');

      await s.setAdvancedSettings(SettingsGroup.interface, true);
      await settle(t, 2);
      await t.scrollUntilVisible(
        find.byKey(_tile),
        200,
        scrollable: settingsContent(),
        maxScrolls: 60,
      );
      await settle(t, 2);
      expect(find.text(title), findsWidgets);
      expect(KColors.palette, KColors.defaultPalette);

      await t.tap(find.byKey(_tile));
      await settle(t, 3);
      expect(find.text(silver), findsOneWidget);
      await t.tap(find.byKey(ValueKey(_option('graphite-silver'))));
      await settle(t, 4);
      expect(s.designPalette.value, 'graphite-silver');
      expect(prefs.values[Preferences.designPalette], 'graphite-silver');
      expect(KColors.palette, PaPalette.graphiteSilver);
      expect(KColors.accent, PaPalette.graphiteSilver.dark.accentDefault);
      expect(
        player.PaTokens.palette,
        PaPalette.graphiteSilver,
        reason: 'the player follows',
      );
      // Kept after a restart.
      final again = await demoServices(preferences: prefs);
      expect(again.designPalette.value, 'graphite-silver', reason: 'kept');

      // «по умолчанию» clears the choice.
      await t.tap(find.byKey(_tile));
      await settle(t, 3);
      await t.tap(find.byKey(ValueKey(_option('bordeaux-graphite'))));
      await settle(t, 4);
      expect(s.designPalette.value, isNull);
      expect(prefs.values[Preferences.designPalette], isNull);
      expect(KColors.palette, PaPalette.bordeauxGraphite);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  // Badges on the accent fill take the palette's label on the accent: white
  // on the burgundy one, graphite on the silver one (light accent).
  for (final palette in [
    PaPalette.bordeauxGraphite,
    PaPalette.graphiteSilver,
  ]) {
    testWidgets('badges on the accent use the on-accent label '
        '(${palette == PaPalette.graphiteSilver ? 'silver' : 'burgundy'})', (
      t,
    ) async {
      KColors.palette = palette;
      await t.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              EpisodesLeftMark(count: 3),
              WatchMark(state: WatchArt.watched),
            ],
          ),
        ),
      );
      final text = t.widget<Text>(find.text('3'));
      expect(text.style?.color, KColors.onAccent);
      final icon = t.widget<Icon>(find.byIcon(Icons.check_rounded));
      expect(icon.color, KColors.onAccent);
      final a = KColors.accent.computeLuminance();
      final b = KColors.onAccent.computeLuminance();
      final ratio = (max(a, b) + .05) / (min(a, b) + .05);
      expect(ratio, greaterThanOrEqualTo(3), reason: 'readable label');
    });
  }

  testWidgets('phone: a saved palette is used on Home, an unknown one is '
      'ignored', (t) async {
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.designPalette, 'graphite-silver');
    final s = await demoServices(preferences: prefs);
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t, 8);
    expect(find.byType(AppShell), findsOneWidget);
    expect(KColors.palette, PaPalette.graphiteSilver);
    await s.setDesignPalette('no-such-palette');
    await settle(t, 2);
    expect(KColors.palette, KColors.defaultPalette);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
