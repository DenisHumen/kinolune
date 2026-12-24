// SPDX-License-Identifier: MPL-2.0
//
// Redesign v2 foundation (DSN-030): the palette background with its
// ambient light under every page, the glass chrome on every form factor
// with the same destinations as before, and the card behaviour of
// palette-v2 — lift and a glass preview after 3 s under the pointer or the
// remote's focus with the other cards greyed out; on a phone a long press
// opens the card menu (UI-063) and no preview.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/backdrop.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/test_app.dart';

const _preview = ValueKey('card-preview');

double _dimOf(WidgetTester t, Finder card) {
  final dims = t.widgetList<PaDim>(
    find.descendant(of: card, matching: find.byType(PaDim)),
  );
  return dims.isEmpty ? 0 : dims.first.amount;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('every page has the even palette backdrop', (t) async {
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(await demoServices()));
    await settle(t);
    expect(find.byType(KBackdrop), findsWidgets);
    // UI-073: no spots of light behind the content.
    expect(find.byType(PaAmbientLight), findsNothing);
    // Shell sections show the shell's backdrop through: one surface behind
    // the glass sidebar and the page, no seam between them.
    expect(
      find.descendant(
        of: find.byType(IndexedStack),
        matching: find.byType(KBackdrop),
      ),
      findsNothing,
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  group('glass chrome keeps every destination', () {
    testWidgets('phone: floating glass tab bar', (t) async {
      setSurface(t, const Size(390, 844), dpr: 2);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: FormFactor.phone),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('nav-tabs-glass')), findsOneWidget);
      for (final label in ['Home', 'Library', 'Music']) {
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('nav-tabs-glass')),
            matching: find.text(label),
          ),
          findsOneWidget,
        );
      }
      expect(find.byKey(const ValueKey('nav-search-glass')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('desktop: drops of glass over the page', (t) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(testApp(await demoServices()));
      await settle(t);
      final bar = find.byKey(const ValueKey('nav-desktop-bar'));
      // One surface of glass, so one blur, for all the drops.
      expect(
        find.descendant(of: bar, matching: find.byType(PaGlassDrops)),
        findsOneWidget,
      );
      for (final label in ['Home', 'Movies', 'TV Shows', 'Music']) {
        expect(
          find.descendant(of: bar, matching: find.text(label)),
          findsOneWidget,
          reason: label,
        );
      }
      for (final tool in ['search', 'settings']) {
        expect(find.byKey(ValueKey('nav-$tool')), findsOneWidget);
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('TV: tabs in a glass capsule', (t) async {
      setSurface(t, const Size(960, 540));
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: FormFactor.tv),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('nav-top-glass')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  testWidgets('desktop: hover lifts, 3 s opens the preview, others grey', (
    t,
  ) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    setSurface(t, const Size(1440, 1200));
    await t.pumpWidget(testApp(await demoServices(), section: Section.home));
    await settle(t, 20);
    final cards = find.byType(LandscapeCard);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(t.getCenter(cards.at(1)));
    await settle(t, 10);
    // Lifted at once, no preview yet.
    expect(find.byKey(_preview), findsNothing);
    final scale = t
        .widgetList<AnimatedScale>(
          find.descendant(
            of: cards.at(1),
            matching: find.byType(AnimatedScale),
          ),
        )
        .first
        .scale;
    expect(scale, greaterThanOrEqualTo(1.06));
    await settle(t, 25);
    expect(find.byKey(_preview), findsOneWidget);
    // The others grey out over 0.5 s.
    await settle(t, 8);
    expect(find.byKey(const ValueKey('card-preview-play')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-preview-details')), findsOneWidget);
    expect(_dimOf(t, cards.at(0)), greaterThan(.9));
    expect(_dimOf(t, cards.at(1)), 0);
    // Away: the preview closes and the others come back.
    await mouse.moveTo(const Offset(5, 1190));
    await settle(t, 10);
    expect(find.byKey(_preview), findsNothing);
    expect(_dimOf(t, cards.at(0)), 0);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('TV: the picture above is the preview, no window over it', (
    t,
  ) async {
    setSurface(t, const Size(960, 540));
    await t.pumpWidget(
      testApp(
        await demoServices(),
        formFactor: FormFactor.tv,
        section: Section.home,
      ),
    );
    await settle(t, 20);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 35);
    // DSN-053: a window here covered the neighbours and «Details».
    expect(find.byKey(_preview), findsNothing);
    final before = FocusManager.instance.primaryFocus;
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    expect(FocusManager.instance.primaryFocus, isNot(before));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('phone: long press opens the card menu, never a preview', (
    t,
  ) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(
      testApp(
        await demoServices(),
        formFactor: FormFactor.phone,
        section: Section.movies,
      ),
    );
    await settle(t, 20);
    await t.longPress(find.byType(PosterCard).first);
    await settle(t, 40);
    expect(find.byKey(_preview), findsNothing);
    expect(find.text('Mark as watched'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
