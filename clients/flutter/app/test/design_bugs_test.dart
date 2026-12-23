// SPDX-License-Identifier: MPL-2.0
//
// Regressions for the bugs found by the design screenshots (UI-023):
// phone navigation highlight on Settings, empty licence page, and the video
// player on a phone in portrait (no overflow, texts in the app language).

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show KColors;
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _phone = Size(390, 844);

Color? _iconColour(WidgetTester t, IconData icon) =>
    t.widget<Icon>(find.byIcon(icon)).color;

void main() {
  setUpAll(loadAppFonts);

  group('phone bottom navigation', () {
    testWidgets('highlights the active tab', (t) async {
      setSurface(t, _phone, dpr: 2);
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.phone,
          section: Section.movies,
        ),
      );
      await settle(t);
      expect(find.byIcon(CupertinoIcons.play_rectangle_fill), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.house_fill), findsNothing);
      // UI-073: told by the accent of the icon, not by a pill.
      expect(
        _iconColour(t, CupertinoIcons.play_rectangle_fill),
        KColors.textPrimary,
      );
    });

    testWidgets('Settings (no tab) highlights nothing, not Home', (t) async {
      setSurface(t, _phone, dpr: 2);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: FormFactor.phone),
      );
      await settle(t);
      expect(find.byIcon(CupertinoIcons.house_fill), findsOneWidget);

      // The avatar on Home opens profile and settings.
      await t.tap(find.byTooltip('Profile and settings'));
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      expect(shell.section, Section.settings);
      expect(find.byIcon(CupertinoIcons.house_fill), findsNothing);
      expect(find.byIcon(CupertinoIcons.play_rectangle_fill), findsNothing);
      expect(find.byKey(const ValueKey('nav-tabs-lens')), findsNothing);

      // Back to a tab restores the highlight.
      await t.tap(find.byIcon(CupertinoIcons.house));
      await settle(t);
      expect(shell.section, Section.home);
      expect(find.byIcon(CupertinoIcons.house_fill), findsOneWidget);
      expect(_iconColour(t, CupertinoIcons.house_fill), KColors.textPrimary);
    });
  });

  testWidgets('licence page lists the app notices', (t) async {
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(
      testApp(await demoServices(), section: Section.settings),
    );
    await settle(t);
    final l = lookupAppLocalizations(const Locale('en'));
    // DSN-029: in the «about» group of Settings.
    await openSettingsGroup(t, 'about');
    await t.ensureVisible(find.text(l.settingsAboutApp('Kinolune')));
    await settle(t, 4);
    await t.tap(find.text(l.settingsAboutApp('Kinolune')));
    await settle(t);
    // PKG-018: the Updates section above pushes the button down.
    await t.ensureVisible(find.text(l.aboutLicenses));
    await settle(t, 4);
    await t.tap(find.text(l.aboutLicenses));
    // LicensePage collects entries asynchronously.
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await settle(t, 20);
    expect(find.byType(LicensePage), findsOneWidget);
    // The list is lazy: more notices (META-030) push some below the fold.
    for (final package in [
      'Kinolune',
      'libmpv',
      'FFmpeg',
      'Inter',
      'TMDB',
      'anime-offline-database',
    ]) {
      final list = pageScrollables().first;
      await t.drag(list, const Offset(0, 10000)); // back to the top
      await settle(t, 2);
      for (var i = 0; i < 40 && find.text(package).evaluate().isEmpty; i++) {
        await t.drag(list, const Offset(0, -100));
        await settle(t, 2);
      }
      expect(find.text(package), findsWidgets, reason: package);
    }
  });

  for (final locale in const [Locale('en'), Locale('ru')]) {
    testWidgets('video player on a phone in portrait ($locale)', (t) async {
      setSurface(t, _phone, dpr: 2);
      final services = await demoServices();
      await services.setLocale(locale);
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.phone,
          section: Section.movies,
        ),
      );
      await settle(t);
      await t.tap(find.text('Harbor Lights').first);
      await settle(t);
      await t.tap(find.byIcon(Icons.play_arrow_rounded).first);
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(t.takeException(), isNull);
      final p = PaPlayerStrings.forLocale(locale);
      expect(find.byTooltip(p.back10), findsOneWidget);
      expect(find.byTooltip(p.subtitles), findsOneWidget);
      for (final key in ['osd-play', 'osd-settings']) {
        final r = t.getRect(find.byKey(ValueKey(key)));
        expect(r.right, lessThanOrEqualTo(_phone.width), reason: key);
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
