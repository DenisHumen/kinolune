// SPDX-License-Identifier: MPL-2.0
//
// DSN-025: motion tokens and primitives. Without Reduce Motion every value
// comes from the tokens; with Reduce Motion (OS flag or app setting) every
// motion duration is zero and there is no scale or parallax; a substituted
// token set changes the durations without any code change.

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

/// A token set with every duration different from the standard one.
final _slowSet = PaMotionTokens.standard.copyWith(
  durationFast: const Duration(milliseconds: 1234),
  crossfadeDebounce: const Duration(milliseconds: 900),
  crossfadeArt: const PaTransition(
    duration: Duration(milliseconds: 2000),
    delay: Duration.zero,
    curve: Curves.linear,
  ),
  focusOutDuration: const Duration(milliseconds: 1500),
  focusResponse: const Duration(milliseconds: 1200),
  previewDelay: const Duration(seconds: 5),
);

/// Captures PaMotion.of at its place in the tree.
class _Probe extends StatelessWidget {
  const _Probe(this.sink);

  final void Function(PaMotion) sink;

  @override
  Widget build(BuildContext context) {
    sink(PaMotion.of(context));
    return const SizedBox();
  }
}

Widget _host(
  Widget child, {
  bool osReduce = false,
  bool appReduce = false,
  PaMotionTokens tokens = PaMotionTokens.standard,
}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: osReduce),
        child: PaMotionSettings(
          tokens: tokens,
          reduceMotion: appReduce,
          child: Center(child: child),
        ),
      ),
    );

Future<PaMotion> _motion(
  WidgetTester tester, {
  bool osReduce = false,
  bool appReduce = false,
  PaMotionTokens tokens = PaMotionTokens.standard,
}) async {
  late PaMotion m;
  await tester.pumpWidget(
    _host(
      _Probe((v) => m = v),
      osReduce: osReduce,
      appReduce: appReduce,
      tokens: tokens,
    ),
  );
  return m;
}

double _scaleOf(WidgetTester tester) {
  final t = tester.widget<Transform>(
    find.byKey(const ValueKey('pa-spring-scale')),
  );
  return t.transform.getMaxScaleOnAxis();
}

Widget _art(String id) => SizedBox(key: ValueKey(id), width: 10, height: 10);

void main() {
  group('PaMotion', () {
    testWidgets('without Reduce Motion the values are the tokens', (
      tester,
    ) async {
      final m = await _motion(tester);
      const t = PaMotionTokens.standard;
      expect(m.reduceMotion, isFalse);
      expect(m.instant, t.durationInstant);
      expect(m.fast, t.durationFast);
      expect(m.normal, t.durationNormal);
      expect(m.slow, t.durationSlow);
      expect(m.emphasized, t.curveEmphasized);
      expect(m.page.duration, t.page.duration);
      expect(m.crossfadeArt.duration, t.crossfadeArt.duration);
      expect(m.countRoll.duration, t.countRoll.duration);
      expect(m.dim.duration, const Duration(milliseconds: 500));
      expect(m.dim.curve, t.curveAccelerate);
      expect(m.previewDelay, const Duration(seconds: 3));
      expect(m.scale(PaTokens.focusScalePoster), PaTokens.focusScalePoster);
      expect(m.offset(PaTokens.focusParallaxOffset), 8);
      // The token set mirrors the flat PaTokens constants.
      expect(t.durationNormal, PaTokens.motionDurationNormal);
      expect(t.previewDelay, PaTokens.motionPreviewDelay);
    });

    for (final (name, os, app) in [
      ('OS', true, false),
      ('app setting', false, true),
    ]) {
      testWidgets('Reduce Motion ($name): durations 0, no scale or parallax', (
        tester,
      ) async {
        final m = await _motion(tester, osReduce: os, appReduce: app);
        expect(m.reduceMotion, isTrue);
        for (final d in [
          m.instant,
          m.fast,
          m.normal,
          m.slow,
          m.focusOut,
          m.crossfadeDebounce,
          m.press.duration,
          m.page.duration,
          m.osd.duration,
          m.hero.duration,
          m.crossfadeArt.duration,
          m.previewIn.duration,
          m.previewOut.duration,
          m.dim.duration,
          m.countRoll.duration,
        ]) {
          expect(d, Duration.zero);
        }
        expect(m.scale(PaTokens.focusScaleCard), 1);
        expect(m.offset(PaTokens.focusParallaxOffset), 0);
        // A delay is not motion: the preview still waits for it.
        expect(m.previewDelay, const Duration(seconds: 3));
      });
    }

    testWidgets('a substituted token set changes durations, no code change', (
      tester,
    ) async {
      final m = await _motion(tester, tokens: _slowSet);
      expect(m.fast, const Duration(milliseconds: 1234));
      expect(m.crossfadeArt.duration, const Duration(milliseconds: 2000));
      expect(m.previewDelay, const Duration(seconds: 5));
      // Unchanged tokens stay standard.
      expect(m.normal, PaMotionTokens.standard.durationNormal);
    });

    test('the focus spring follows response and damping', () {
      const m = PaMotion();
      final s = m.focusSpring;
      expect(s.mass, 1);
      // Period 0.3 s: k = (2π / 0.3)².
      expect(s.stiffness, closeTo(438.6, 0.1));
      // ratio 0.8: c = 0.8 · 2·√(k·m).
      expect(s.damping, closeTo(0.8 * 2 * 20.944, 0.01));
    });

    testWidgets('without PaMotionSettings: standard tokens, OS flag only', (
      tester,
    ) async {
      late PaMotion m;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: _Probe((v) => m = v),
        ),
      );
      expect(identical(m.tokens, PaMotionTokens.standard), isTrue);
      expect(m.reduceMotion, isTrue);
    });
  });

  group('PaSpringScale', () {
    Widget scale(bool active, {bool reduce = false, PaMotionTokens? tokens}) =>
        _host(
          PaSpringScale(
            active: active,
            scale: PaTokens.focusScalePoster,
            child: const SizedBox(width: 100, height: 150),
          ),
          osReduce: reduce,
          tokens: tokens ?? PaMotionTokens.standard,
        );

    testWidgets('springs to the focus scale and back within the tokens', (
      tester,
    ) async {
      await tester.pumpWidget(scale(false));
      expect(_scaleOf(tester), 1);
      await tester.pumpWidget(scale(true));
      await tester.pump(const Duration(milliseconds: 50));
      final mid = _scaleOf(tester);
      expect(mid, greaterThan(1));
      expect(mid, lessThan(PaTokens.focusScalePoster));
      await tester.pumpAndSettle();
      expect(_scaleOf(tester), closeTo(PaTokens.focusScalePoster, 1e-3));
      // Leaving: focus out-duration (200 ms).
      await tester.pumpWidget(scale(false));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_scaleOf(tester), greaterThan(1));
      await tester.pump(const Duration(milliseconds: 101));
      expect(_scaleOf(tester), 1);
    });

    testWidgets('Reduce Motion: no scale at all', (tester) async {
      await tester.pumpWidget(scale(false, reduce: true));
      await tester.pumpWidget(scale(true, reduce: true));
      expect(_scaleOf(tester), 1);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_scaleOf(tester), 1);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a substituted token set changes the out duration', (
      tester,
    ) async {
      await tester.pumpWidget(scale(true, tokens: _slowSet));
      expect(_scaleOf(tester), closeTo(PaTokens.focusScalePoster, 1e-3));
      await tester.pumpWidget(scale(false, tokens: _slowSet));
      await tester.pump(const Duration(milliseconds: 1000));
      expect(_scaleOf(tester), greaterThan(1));
      await tester.pump(const Duration(milliseconds: 501));
      expect(_scaleOf(tester), 1);
    });
  });

  group('PaAnimatedSwap', () {
    Widget swap(String id, {bool reduce = false, PaMotionTokens? tokens}) =>
        _host(
          PaAnimatedSwap(child: _art(id)),
          osReduce: reduce,
          tokens: tokens ?? PaMotionTokens.standard,
        );

    testWidgets('debounces, then crossfades over crossfade-art', (
      tester,
    ) async {
      await tester.pumpWidget(swap('a'));
      await tester.pumpWidget(swap('b'));
      // Inside the 200 ms debounce: still only the old art.
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey('b')), findsNothing);
      // A quick move on to c restarts the debounce: b never shows.
      await tester.pumpWidget(swap('c'));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('c')), findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      // Fading: both a and c, never b.
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey('c')), findsOneWidget);
      expect(find.byKey(const ValueKey('b')), findsNothing);
      // crossfade-art is 700 ms.
      await tester.pump(const Duration(milliseconds: 401));
      await tester.pump();
      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(find.byKey(const ValueKey('c')), findsOneWidget);
    });

    testWidgets('A → B → A while A still fades out (UI-060)', (tester) async {
      await tester.pumpWidget(swap('a'));
      await tester.pumpWidget(swap('b'));
      await tester.pump(const Duration(milliseconds: 210));
      await tester.pump(const Duration(milliseconds: 100));
      // a is fading out; a comes back: no duplicate key, a ends up shown.
      await tester.pumpWidget(swap('a'));
      await tester.pump(const Duration(milliseconds: 210));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey('b')), findsNothing);
    });

    testWidgets('Reduce Motion: swapped at once', (tester) async {
      await tester.pumpWidget(swap('a', reduce: true));
      await tester.pumpWidget(swap('b', reduce: true));
      await tester.pump();
      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(find.byKey(const ValueKey('b')), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('a substituted token set changes debounce and fade', (
      tester,
    ) async {
      await tester.pumpWidget(swap('a', tokens: _slowSet));
      await tester.pumpWidget(swap('b', tokens: _slowSet));
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.byKey(const ValueKey('b')), findsNothing);
      await tester.pump(const Duration(milliseconds: 101));
      await tester.pump(const Duration(milliseconds: 1900));
      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 101));
      await tester.pump();
      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(find.byKey(const ValueKey('b')), findsOneWidget);
    });
  });

  group('PaHero', () {
    test('tags pair by kind and id', () {
      expect(const PaHeroTag.poster('x'), const PaHeroTag.poster('x'));
      expect(
        const PaHeroTag.poster('x').hashCode,
        const PaHeroTag.poster('x').hashCode,
      );
      expect(const PaHeroTag.poster('x'), isNot(const PaHeroTag.backdrop('x')));
      expect(const PaHeroTag.poster('x'), isNot(const PaHeroTag.poster('y')));
    });

    for (final reduce in [false, true]) {
      testWidgets(
          'hero flight ${reduce ? 'off' : 'on'} '
          '${reduce ? 'with' : 'without'} Reduce Motion', (tester) async {
        await tester.pumpWidget(
          _host(
            const PaHero(
              tag: PaHeroTag.poster('m1'),
              child: SizedBox(width: 10, height: 10),
            ),
            osReduce: reduce,
          ),
        );
        final mode = tester.widget<HeroMode>(find.byType(HeroMode));
        expect(mode.enabled, !reduce);
        expect(
          tester.widget<Hero>(find.byType(Hero)).tag,
          const PaHeroTag.poster('m1'),
        );
      });
    }
  });

  test('no literal colours in motion.dart (UI-003 rule)', () {
    // Tests run with the package root as the working directory.
    final src = File('lib/src/motion.dart').readAsStringSync();
    expect(RegExp(r'Color\(0x|Colors\.').hasMatch(src), isFalse);
  });

  group('PaAnimatedSize', () {
    // Relaid out from inside, as a form is when a hint appears under a field:
    // the size changes while the layout is running.
    Widget sized(double height, {bool reduce = false}) => _host(
          Builder(
            builder: (context) => PaAnimatedSize(
              duration: PaMotion.of(context).normal,
              child: LayoutBuilder(
                builder: (_, constraints) =>
                    SizedBox(width: 10, height: height),
              ),
            ),
          ),
          osReduce: reduce,
        );
    double height(WidgetTester t) =>
        t.getSize(find.byType(PaAnimatedSize)).height;

    testWidgets('follows its child with motion', (tester) async {
      await tester.pumpWidget(sized(100));
      await tester.pumpWidget(sized(200));
      expect(height(tester), 100);
      await tester.pumpAndSettle();
      expect(height(tester), 200);
    });

    testWidgets('Reduce Motion: its new size at once, no error (BUG-432)', (
      tester,
    ) async {
      await tester.pumpWidget(sized(100, reduce: true));
      for (final h in [200.0, 50.0, 300.0]) {
        await tester.pumpWidget(sized(h, reduce: true));
        expect(tester.takeException(), isNull);
        expect(height(tester), h);
      }
    });

    testWidgets('its child lives on when motion is switched off', (
      tester,
    ) async {
      Widget field({required bool reduce}) => _host(
            Builder(
              builder: (context) => PaAnimatedSize(
                duration: PaMotion.of(context).normal,
                child: const _Kept(),
              ),
            ),
            osReduce: reduce,
          );
      await tester.pumpWidget(field(reduce: false));
      final state = tester.state(find.byType(_Kept));
      await tester.pumpWidget(field(reduce: true));
      expect(tester.state(find.byType(_Kept)), same(state));
    });
  });
}

class _Kept extends StatefulWidget {
  const _Kept();

  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> {
  @override
  Widget build(BuildContext context) => const SizedBox(width: 10, height: 10);
}
