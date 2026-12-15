// SPDX-License-Identifier: MPL-2.0
//
// UI-073: the app looks and moves like an Apple app: an even background
// without spots of light, flat groups, the system typeface, the push from
// the right and the swipe back on iOS.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/backdrop.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/k_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/test_app.dart';

const _phone = Size(390, 844);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('no drifting light behind the pages', (t) async {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    addTearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);
    setSurface(t, _phone);
    await t.pumpWidget(
      testApp(
        await demoServices(),
        formFactor: FormFactor.phone,
        section: Section.shows,
      ),
    );
    await settle(t, 12);
    expect(find.byType(KBackdrop), findsWidgets);
    expect(find.byType(PaAmbientLight), findsNothing);
    await t.tap(find.byType(PosterCard).first);
    await settle(t, 20);
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    expect(find.byType(PaAmbientLight), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('settings are flat groups', (
    t,
  ) async {
    for (final (name, ff, size) in [
      ('phone', FormFactor.phone, _phone),
      ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ]) {
      setSurface(t, size);
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: ff,
          section: Section.settings,
        ),
      );
      await settle(t, 12);
      final group = find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(KPanel),
      );
      expect(group, findsWidgets);
      expect(
        find.descendant(of: group.first, matching: find.byType(PaGlass)),
        findsNothing,
      );
      await capture(t, 'settings-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }
  });

  testWidgets(
    'iOS: a swipe from the edge goes back',
    (t) async {
      setSurface(t, _phone);
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.phone,
          section: Section.shows,
        ),
      );
      await settle(t, 12);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      expect(find.byType(ShowDetailScreen), findsOneWidget);
      final g = await t.startGesture(const Offset(4, 420));
      for (var i = 0; i < 10; i++) {
        await g.moveBy(const Offset(30, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await settle(t, 20);
      expect(find.byType(ShowDetailScreen), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'iOS: the system typeface on the phone, Inter elsewhere',
    (t) async {
      final ios = debugDefaultTargetPlatformOverride == TargetPlatform.iOS;
      final phone = buildKinoluneTheme(FormFactor.phone).textTheme;
      expect(
        phone.bodyMedium!.fontFamily,
        ios ? 'CupertinoSystemText' : kFontFamily,
      );
      expect(
        phone.headlineLarge!.fontFamily,
        ios ? 'CupertinoSystemDisplay' : kFontFamily,
      );
      expect(
        buildKinoluneTheme(FormFactor.tv).textTheme.bodyMedium!.fontFamily,
        kFontFamily,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
