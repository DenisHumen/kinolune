// SPDX-License-Identifier: MPL-2.0
//
// DSN-012: ambient light and the device performance profile. Ambient light
// drifts by default, stands still under Reduce Motion or a reduced profile
// and is not drawn under «Reduce transparency» or high contrast; Fire TV
// and weak TV boxes get the reduced profile, which also turns PaGlass
// opaque. Goldens: art-coloured ambient light under the glass, in the glass
// mode and in the fallback.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

const _fireTvStick = PaDeviceFacts(
  manufacturer: 'Amazon',
  model: 'AFTSSS',
  television: true,
  memoryMb: 1024,
);

Widget _ambient({
  PaPerformanceProfile performance = PaPerformanceProfile.full,
  bool reduceTransparency = false,
  bool highContrast = false,
  bool disableAnimations = false,
  bool appReduceMotion = false,
  void Function(PaAmbientMode)? onMode,
}) {
  return MediaQuery(
    data: MediaQueryData(
      highContrast: highContrast,
      disableAnimations: disableAnimations,
    ),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: PaMotionSettings(
        reduceMotion: appReduceMotion,
        child: PaGlassSettings(
          performance: performance,
          reduceTransparency: reduceTransparency,
          child: Builder(builder: (context) {
            onMode?.call(PaAmbientLight.modeOf(context));
            return const PaAmbientLight(
              colour: PaTokens.accentDefault,
              child: SizedBox(width: 200, height: 120),
            );
          }),
        ),
      ),
    ),
  );
}

/// Ambient light from a poster colour with two glass panels over it.
Widget _board(PaGlassMode mode) {
  final bg = PaColorScheme.dark.bgBase;
  final art = PaAccent.muted(PaAccent.ensureContrast(PaTokens.accentLive, bg),
      saturation: 0.8);
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: RepaintBoundary(
        key: const ValueKey('board'),
        child: SizedBox(
          width: 480,
          height: 270,
          child: ColoredBox(
            color: bg,
            child: PaAmbientLight(
              colour: art,
              secondary: PaTokens.accentDefault,
              intensity: 0.12,
              mode: PaAmbientMode.still,
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Row(
                  children: [
                    for (final level in [
                      PaGlassLevel.thin,
                      PaGlassLevel.thick
                    ]) ...[
                      if (level == PaGlassLevel.thick)
                        const SizedBox(width: 32),
                      Expanded(
                        child: PaGlass(
                          level: level,
                          mode: mode,
                          borderRadius: BorderRadius.circular(20),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('performance profile', () {
    test('Fire TV gets the reduced profile', () {
      expect(_fireTvStick.fireTv, isTrue);
      expect(_fireTvStick.profile, PaPerformanceProfile.reduced);
      // Even a Fire TV Cube with more memory: the Fire OS GPU stays weak.
      expect(
        const PaDeviceFacts(
                manufacturer: 'Amazon',
                model: 'AFTGAZL',
                television: true,
                memoryMb: 4096)
            .profile,
        PaPerformanceProfile.reduced,
      );
    });

    test('other TV boxes by memory', () {
      const shield = PaDeviceFacts(
          manufacturer: 'NVIDIA',
          model: 'SHIELD Android TV',
          television: true,
          memoryMb: 3072);
      const chromecast = PaDeviceFacts(
          manufacturer: 'Google',
          model: 'Chromecast',
          television: true,
          memoryMb: 2048);
      expect(shield.profile, PaPerformanceProfile.full);
      expect(chromecast.profile, PaPerformanceProfile.reduced);
      // Unknown memory: not a reason by itself.
      expect(const PaDeviceFacts(television: true).profile,
          PaPerformanceProfile.full);
    });

    test('phones: low RAM and battery saver', () {
      const phone = PaDeviceFacts(
          manufacturer: 'Google', model: 'Pixel 8', memoryMb: 8192);
      expect(phone.profile, PaPerformanceProfile.full);
      expect(const PaDeviceFacts(lowRam: true).profile,
          PaPerformanceProfile.reduced);
      expect(const PaDeviceFacts(powerSave: true, memoryMb: 8192).profile,
          PaPerformanceProfile.reduced);
      // An Amazon tablet is not a Fire TV.
      expect(
          const PaDeviceFacts(
                  manufacturer: 'Amazon', model: 'KFTRWI', memoryMb: 3072)
              .profile,
          PaPerformanceProfile.full);
    });

    test('facts from the platform map', () {
      final f = PaDeviceFacts.fromMap(<Object?, Object?>{
        'manufacturer': 'Amazon',
        'model': 'AFTSSS',
        'tv': true,
        'lowRam': false,
        'memoryMb': 1024,
        'powerSave': false,
      });
      expect(f, _fireTvStick);
      expect(PaDeviceFacts.fromMap(const {}), const PaDeviceFacts());
    });

    testWidgets('on a Fire TV Stick the glass has no blur', (tester) async {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: PaGlassSettings(
          performance: _fireTvStick.profile,
          child: const Center(
            child: PaGlass(child: SizedBox(width: 100, height: 60)),
          ),
        ),
      ));
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('ambient light', () {
    bool drifting(WidgetTester tester) => tester
        .state<PaAmbientLightState>(find.byType(PaAmbientLight))
        .drifting;

    testWidgets('drifts by default', (tester) async {
      late PaAmbientMode mode;
      await tester.pumpWidget(_ambient(onMode: (m) => mode = m));
      expect(mode, PaAmbientMode.animated);
      expect(drifting(tester), isTrue);
      // Redrawn by a 10 fps timer, not every display frame.
      expect(tester.hasRunningAnimations, isFalse);
      expect(
          find.descendant(
              of: find.byType(PaAmbientLight),
              matching: find.byType(CustomPaint)),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (name, widget) in [
      ('OS Reduce Motion', _ambient(disableAnimations: true)),
      ('app Reduce Motion', _ambient(appReduceMotion: true)),
      ('reduced profile', _ambient(performance: PaPerformanceProfile.reduced)),
    ]) {
      testWidgets('stands still: $name', (tester) async {
        await tester.pumpWidget(widget);
        expect(drifting(tester), isFalse);
        expect(
            find.descendant(
                of: find.byType(PaAmbientLight),
                matching: find.byType(CustomPaint)),
            findsOneWidget);
      });
    }

    for (final (name, widget) in [
      ('Reduce transparency', _ambient(reduceTransparency: true)),
      ('high contrast', _ambient(highContrast: true)),
    ]) {
      testWidgets('is off: $name', (tester) async {
        await tester.pumpWidget(widget);
        expect(drifting(tester), isFalse);
        expect(
            find.descendant(
                of: find.byType(PaAmbientLight),
                matching: find.byType(CustomPaint)),
            findsNothing);
      });
    }

    testWidgets('stops drifting when Reduce Motion turns on', (tester) async {
      await tester.pumpWidget(_ambient());
      expect(drifting(tester), isTrue);
      await tester.pumpWidget(_ambient(appReduceMotion: true));
      expect(drifting(tester), isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a forced mode wins over the context', (tester) async {
      PaAmbientLight.forceMode = PaAmbientMode.off;
      addTearDown(() => PaAmbientLight.forceMode = null);
      await tester.pumpWidget(_ambient());
      expect(
          find.descendant(
              of: find.byType(PaAmbientLight),
              matching: find.byType(CustomPaint)),
          findsNothing);
    });

    testWidgets('the global switch and a muted ticker stop the drift',
        (tester) async {
      PaAmbientLight.driftEnabled = false;
      addTearDown(() => PaAmbientLight.driftEnabled = true);
      await tester.pumpWidget(_ambient());
      expect(drifting(tester), isFalse);
      PaAmbientLight.driftEnabled = true;
      await tester.pumpWidget(TickerMode(enabled: false, child: _ambient()));
      expect(drifting(tester), isFalse);
      await tester.pumpWidget(TickerMode(enabled: true, child: _ambient()));
      expect(drifting(tester), isTrue);
      await tester.pump(PaAmbientLight.frameInterval * 3);
      expect(drifting(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('goldens', () {
    for (final mode in PaGlassMode.values) {
      testWidgets('art ambient light under glass, ${mode.name}',
          (tester) async {
        await tester.pumpWidget(_board(mode));
        await expectLater(find.byKey(const ValueKey('board')),
            matchesGoldenFile('goldens/ambient_${mode.name}.png'));
      });
    }
  });
}
