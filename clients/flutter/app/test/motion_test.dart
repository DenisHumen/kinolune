// SPDX-License-Identifier: MPL-2.0
//
// DSN-013: motion of the app on the DSN-025 tokens. With Reduce Motion (the
// OS flag or the app's own setting) there is no focus scale, no parallax
// light or tilt, and pages only fade in.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/reduce_motion.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/test_app.dart';

Widget _host(
  Widget child, {
  FormFactor formFactor = FormFactor.tv,
  bool osReduce = false,
  bool appReduce = false,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: osReduce),
    child: PaMotionSettings(
      reduceMotion: appReduce,
      child: FormFactorScope(
        formFactor: formFactor,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: child),
        ),
      ),
    ),
  ),
);

Widget _card(FocusNode node) => KFocusable(
  focusNode: node,
  onActivate: () {},
  builder: (_, _) => const SizedBox(width: 100, height: 150),
);

double _scale(WidgetTester t) =>
    t.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;

/// The centre of the light's gradient over the card.
AlignmentGeometry _light(WidgetTester t) {
  final box = t.widget<DecoratedBox>(
    find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).gradient is RadialGradient,
    ),
  );
  return ((box.decoration as BoxDecoration).gradient! as RadialGradient).center;
}

void main() {
  // BUG-134: iOS reports «Reduce Motion» apart from `disableAnimations`,
  // the only flag the screens, PaMotion and the player read.
  for (final (name, features) in [
    ('iOS Reduce Motion', const FakeAccessibilityFeatures(reduceMotion: true)),
    (
      'Android Remove animations',
      const FakeAccessibilityFeatures(disableAnimations: true),
    ),
    ('neither', const FakeAccessibilityFeatures()),
  ]) {
    testWidgets('the app follows the system: $name', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue = features;
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      setSurface(t, const Size(390, 844), dpr: 2);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: FormFactor.phone),
      );
      await settle(t);
      final screen = t.element(find.byType(Scaffold).first);
      expect(PaMotion.of(screen).reduceMotion, name != 'neither');
      expect(MediaQuery.disableAnimationsOf(screen), name != 'neither');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  for (final reduce in [true, false]) {
    testWidgets('a sheet ${reduce ? 'appears in place' : 'slides up'} '
        '(iOS Reduce Motion: $reduce)', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(reduceMotion: reduce);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      setSurface(t, const Size(390, 844), dpr: 2);
      await t.pumpWidget(
        MaterialApp(
          builder: (_, child) => SystemReduceMotion(
            child: FormFactorScope(formFactor: FormFactor.phone, child: child!),
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showKSheet<void>(
                context: context,
                builder: (_) => const SizedBox(height: 300),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      final sheet = find.byKey(const ValueKey('k-sheet-glass'));
      final first = t.getTopLeft(sheet).dy;
      await t.pumpAndSettle();
      final last = t.getTopLeft(sheet).dy;
      expect(first, reduce ? last : greaterThan(last));
    });
  }

  group('KFocusable', () {
    for (final (name, os, app) in [
      ('the OS flag', true, false),
      ('the app setting', false, true),
    ]) {
      testWidgets('Reduce Motion by $name: no scale, no parallax light', (
        t,
      ) async {
        final node = FocusNode();
        addTearDown(node.dispose);
        await t.pumpWidget(_host(_card(node), osReduce: os, appReduce: app));
        node.requestFocus();
        await t.pump();
        expect(_scale(t), 1);
        final before = _light(t);
        // The breathing light of the TV does not run: nothing moves.
        await t.pump(const Duration(milliseconds: 1600));
        expect(_light(t), before);
        expect(t.binding.hasScheduledFrame, isFalse);
      });
    }

    testWidgets('desktop hover with Reduce Motion: the light stays put', (
      t,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await t.pumpWidget(
        _host(_card(node), formFactor: FormFactor.desktop, osReduce: true),
      );
      final g = await t.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(g.removePointer);
      await g.addPointer(location: t.getTopLeft(find.byType(KFocusable)));
      await t.pump();
      final before = _light(t);
      await g.moveTo(
        t.getBottomRight(find.byType(KFocusable)) - const Offset(2, 2),
      );
      await t.pump();
      expect(_light(t), before);
      expect(_scale(t), 1);
    });

    testWidgets('without Reduce Motion: the focus scales and the light moves', (
      t,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await t.pumpWidget(_host(_card(node)));
      node.requestFocus();
      await t.pump();
      expect(_scale(t), greaterThan(1));
      final before = _light(t);
      await t.pump(const Duration(milliseconds: 1600));
      expect(_light(t), isNot(before));
      // Unfocus stops the breathing light so the test can end.
      node.unfocus();
      await t.pumpAndSettle();
    });
  });

  group('page transition', () {
    Future<void> push(WidgetTester t, {required bool reduce}) async {
      final nav = GlobalKey<NavigatorState>();
      if (reduce) {
        t.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      }
      await t.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          theme: buildKinoluneTheme(FormFactor.desktop),
          home: const Text('home'),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Text('next')),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
    }

    testWidgets('slides and fades over motion.page', (t) async {
      await push(t, reduce: false);
      // The pushed page (the first route has one too, settled); the inner
      // one is of a TV and stands here.
      final page = find.byKey(const ValueKey('page-transition')).last;
      expect(
        find.descendant(of: page, matching: find.byType(SlideTransition)).first,
        findsOneWidget,
      );
      // Done within motion.page.
      await t.pump(PaTokens.motionPage.duration);
      expect(t.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('Reduce Motion: only a fade', (t) async {
      await push(t, reduce: true);
      final page = find.byKey(const ValueKey('reduced-motion-transition')).last;
      expect(
        find.descendant(of: page, matching: find.byType(SlideTransition)),
        findsNothing,
      );
      await t.pumpAndSettle();
    });
  });
}
