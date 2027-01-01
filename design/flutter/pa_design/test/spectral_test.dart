// SPDX-License-Identifier: MPL-2.0
//
// DSN-053: where the light on the glass stands, and the quieter edge.
import 'dart:ui' show PointerDeviceKind;

import 'dart:ui' show SemanticsRole;

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  tearDown(PaSpectral.reset);

  const box = Rect.fromLTWH(100, 100, 200, 50);

  test('at rest the light comes from the upper left', () {
    final d = PaLight().towards(box);
    expect(d.dx, lessThan(0));
    expect(d.dy, lessThan(0));
    expect(d.distance, lessThanOrEqualTo(1));
  });

  test('a tilt of the device moves the light the other way', () {
    final light = PaLight();
    final rest = light.towards(box);
    var told = 0;
    light
      ..addListener(() => told++)
      ..tilt = const Offset(-.6, 0);
    expect(light.towards(box).dx, greaterThan(rest.dx));
    // A tremble of the hand is not a move.
    light.tilt = const Offset(-.605, 0);
    expect(told, 1);
    light.tilt = const Offset(-9, 9);
    expect(light.tilt, const Offset(-1, 1));
    expect(light.towards(box).distance, lessThanOrEqualTo(1.0001));
  });

  Widget app(PaLight? Function(PaLight?) see, {bool still = false}) =>
      MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: PaLightScope(
            child: Builder(builder: (context) {
              see(PaLightScope.maybeOf(context));
              return const SizedBox.expand();
            }),
          ),
        ),
      );

  testWidgets('the light glides to the mouse and rests', (t) async {
    late PaLight light;
    await t.pumpWidget(app((l) => light = l!));
    final mouse = await t.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.moveTo(const Offset(20, 20));
    await t.pump();
    await mouse.moveTo(const Offset(290, 125));
    await t.pump(const Duration(milliseconds: 16));
    await t.pump(const Duration(milliseconds: 16));
    expect(light.pointer!.dx, inExclusiveRange(20, 290), reason: 'on its way');
    await t.pumpAndSettle();
    expect(light.pointer, const Offset(290, 125));
    expect(light.towards(box).dx, greaterThan(.5));
    await mouse.removePointer();
  });

  testWidgets('Reduce Motion: the light stays where it is', (t) async {
    late PaLight light;
    await t.pumpWidget(app((l) => light = l!, still: true));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.moveTo(const Offset(300, 200));
    await t.pumpAndSettle();
    expect(light.pointer, isNull);
    await mouse.removePointer();
  });

  testWidgets(
      'loading under Reduce Motion is a whole ring that breathes, not '
      'a progress that stands still', (t) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(const MediaQuery(
      data: MediaQueryData(disableAnimations: true),
      child: Center(
        child: SizedBox.square(dimension: 40, child: PaMoonRing(busy: true)),
      ),
    ));
    final ring = find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Edge');
    expect(ring, isNot(paints..arc()));
    double there() => t
        .widget<Opacity>(
            find.ancestor(of: ring, matching: find.byType(Opacity)))
        .opacity;
    await t.pump(const Duration(milliseconds: 100));
    final low = there();
    await t.pump(const Duration(milliseconds: 1000));
    expect(there(), greaterThan(low + .3));
    expect(t.getSemantics(ring).role, SemanticsRole.loadingSpinner);
    semantics.dispose();
    await t.pumpWidget(const MediaQuery(
      data: MediaQueryData(),
      child: Center(
        child: SizedBox.square(dimension: 40, child: PaMoonRing(busy: true)),
      ),
    ));
    expect(t.hasRunningAnimations, isTrue);
  });

  testWidgets('without the shader or on a weak device a plain line is drawn',
      (t) async {
    Future<void> pump(PaPerformanceProfile p) => t.pumpWidget(Center(
          child: PaGlassSettings(
            performance: p,
            child: const SizedBox.square(
              dimension: 60,
              child: PaMoonRing(progress: .4),
            ),
          ),
        ));
    final ring = find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Edge');
    await pump(PaPerformanceProfile.full);
    expect(ring, paints..arc());
    await pump(PaPerformanceProfile.reduced);
    expect(ring, paints..arc());
  });

  group('a ring that lives (a TV)', () {
    test('half a turn at once, then a turn in 16 seconds, then rest', () {
      var turned = 0.0;
      const dt = .001;
      for (var s = 0.0; s < PaRingPace.answers; s += dt) {
        turned += (PaRingPace.walk + PaRingPace.answer(s)) * dt;
      }
      expect(turned, closeTo(.5, .01));
      expect(PaRingPace.answer(PaRingPace.answers), 0);
      expect(PaRingPace.calm(7.9), 1);
      expect(PaRingPace.calm(9.5), 0);
    });

    late ChangeNotifier presses;
    setUp(() => presses = ChangeNotifier());
    tearDown(() => presses.dispose());

    Widget ring({
      bool active = true,
      bool still = false,
      PaPerformanceProfile performance = PaPerformanceProfile.full,
    }) =>
        MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: PaGlassSettings(
            performance: performance,
            child: Center(
              child: SizedBox.square(
                dimension: 40,
                child: PaMoonRing(
                  progress: .4,
                  active: active,
                  awake: presses,
                ),
              ),
            ),
          ),
        );
    Future<void> wait(WidgetTester t, double seconds) async {
      for (var i = 0; i < seconds * 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    // ignore: invalid_use_of_protected_member
    void press() => presses.notifyListeners();

    testWidgets('it comes with the focus on it, rests, and a press wakes it',
        (t) async {
      await t.pumpWidget(ring());
      expect(t.hasRunningAnimations, isTrue);
      await wait(t, 7);
      expect(t.hasRunningAnimations, isTrue);
      press();
      await wait(t, 7);
      expect(t.hasRunningAnimations, isTrue, reason: 'pressed since');
      await wait(t, 3);
      expect(t.hasRunningAnimations, isFalse);
      press();
      await t.pump();
      expect(t.hasRunningAnimations, isTrue);
      await t.pumpWidget(ring(active: false));
      await wait(t, .2);
      expect(t.hasRunningAnimations, isFalse, reason: 'the focus has left');
      press();
      await t.pump();
      expect(t.hasRunningAnimations, isFalse);
    });

    testWidgets('it stands with less motion and on a weak device', (t) async {
      await t.pumpWidget(ring(still: true));
      press();
      await t.pump();
      expect(t.hasRunningAnimations, isFalse);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(ring(performance: PaPerformanceProfile.reduced));
      press();
      await t.pump();
      expect(t.hasRunningAnimations, isFalse);
    });
  });
}
