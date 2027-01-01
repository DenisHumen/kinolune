// SPDX-License-Identifier: MPL-2.0
//
// DSN-063: in and out of the TV mode under a soft light
// (docs/design/tv-mode.md 7.1, 7.2). With KINOLUNE_SCREENSHOTS_DIR set the
// frames go there.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/app_links.dart' show LaunchLinks;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/entry/tv_curtain.dart';
import 'package:kinolune/tv_mode/entry/tv_trial.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:kinolune/tv_mode/tv_quality.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlassSettings;

import 'support/test_app.dart';

final _curtain = find.byKey(const ValueKey('tv-curtain'));
final _moon = find.byKey(const ValueKey('tv-curtain-moon'));
final _tvMenu = find.byKey(const ValueKey('nav-top-menu'));

Animation<double> _dark(WidgetTester t) => t
    .widget<FadeTransition>(
      find
          .descendant(of: _curtain, matching: find.byType(FadeTransition))
          .first,
    )
    .opacity;

void main() {
  setUpAll(loadAppFonts);

  Future<TvMode> open(
    WidgetTester t, {
    Future<void> Function(bool on)? window,
    bool calm = false,
  }) async {
    setSurface(t, const Size(1440, 900));
    if (calm) {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    }
    final mode = TvMode(
      preferences: MemoryPreferences(),
      supported: true,
      fullscreen: window ?? (_) async {},
    );
    final s = await demoServices(tvMode: mode);
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    return mode;
  }

  Future<void> over(WidgetTester t, int ms) async {
    for (var i = 0; i < ms; i += 20) {
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 4);
  }

  for (final section in Section.values) {
    testWidgets('the remote has a place to start from: ${section.name} '
        '(BUG-762)', (t) async {
      final mode = await open(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      shell.select(section);
      await settle(t, 8);
      // Somebody clicked «TV mode» with the mouse.
      FocusManager.instance.primaryFocus?.unfocus();
      mode.enter();
      await over(t, 4000);
      final focus = FocusManager.instance.primaryFocus;
      expect(focus, isNot(isA<FocusScopeNode>()));
      expect(focus?.context, isNotNull);
      final before = focus;
      // The shows of the demo are one row: «Down» has nowhere to go there.
      for (final key in [
        LogicalKeyboardKey.arrowDown,
        if (section == Section.shows) LogicalKeyboardKey.arrowRight,
      ]) {
        await t.sendKeyEvent(key);
        await over(t, 400);
      }
      expect(FocusManager.instance.primaryFocus, isNot(same(before)));
      await close(t);
    });
  }

  testWidgets('DSN-062: the trial is under the curtain, once', (t) async {
    setSurface(t, const Size(1440, 900));
    final mode = TvMode(
      preferences: MemoryPreferences(),
      supported: true,
      fullscreen: (_) async {},
    );
    addTearDown(mode.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: PaGlassSettings(
          child: TvCurtain(
            mode: mode,
            trial: true,
            child: ListenableBuilder(
              listenable: mode,
              builder: (_, _) => TvRoot(
                enabled: mode.on,
                quality: mode.quality,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    final scene = find.byType(TvTrialScene);
    mode.toggle();
    await over(t, 800);
    expect(mode.on, isTrue);
    expect(scene, findsOneWidget);
    expect(_dark(t).value, 1, reason: 'nobody sees it');
    for (var i = 0; i < TvTrialFrames.warmUp + TvTrialFrames.enough; i++) {
      mode.quality.timed(const Duration(milliseconds: 30), Duration.zero);
    }
    await over(t, 60);
    expect(mode.quality.quiet, isTrue);
    expect(scene, findsNothing);
    await over(t, 700);
    expect(_curtain, findsNothing);

    mode.toggle();
    await over(t, 1200);
    mode.toggle();
    await over(t, 800);
    expect(scene, findsNothing, reason: 'it knows');
    await over(t, 700);

    // «Measured anew», and the frames do not come: it waits no longer.
    await mode.quality.forget();
    mode.toggle();
    await over(t, 1200);
    mode.toggle();
    await over(t, 800);
    expect(scene, findsOneWidget);
    await over(t, TvTrialFrames.longest.inMilliseconds + 800);
    expect(_curtain, findsNothing);
    await close(t);
  });

  testWidgets('the window changes only when nothing is seen of it', (t) async {
    double? darkness;
    late Animation<double> dark;
    final mode = await open(t, window: (_) async => darkness = dark.value);
    t.state<AppShellState>(find.byType(AppShell)).select(Section.movies);
    await settle(t);
    mode.toggle();
    await over(t, 140);
    expect(mode.on, isFalse, reason: 'the light goes down first');
    dark = _dark(t);
    expect(dark.value, inExclusiveRange(.1, .9));
    await capture(t, 'dsn-063-in-1');
    await over(t, 200);
    expect(mode.on, isTrue);
    expect(darkness, 1);
    await capture(t, 'dsn-063-in-2');
    await over(t, 260);
    expect(_tvMenu, findsOneWidget);
    await capture(t, 'dsn-063-in-3');
    await over(t, 800);
    expect(_curtain, findsNothing);
    expect(
      t.state<AppShellState>(find.byType(AppShell)).section,
      Section.movies,
      reason: 'the same page',
    );

    darkness = null;
    mode.toggle();
    await over(t, 100);
    expect(mode.on, isTrue);
    await over(t, 900);
    expect(darkness, 1);
    expect(mode.on, isFalse);
    expect(_curtain, findsNothing);
    expect(_tvMenu, findsNothing);
    await close(t);
  });

  testWidgets('a slow window: the crescent, and a press waits', (t) async {
    final window = Completer<void>();
    final mode = await open(t, window: (_) => window.future);
    mode.toggle();
    await over(t, 400);
    expect(_moon, findsNothing);
    mode.toggle();
    await over(t, 500);
    expect(_moon, findsOneWidget, reason: 'never an empty black screen');
    await capture(t, 'dsn-063-moon');
    window.complete();
    await over(t, 1200);
    expect(mode.on, isTrue, reason: 'the second press was not one');
    expect(_curtain, findsNothing);
    mode.toggle();
    await over(t, 1200);
    expect(mode.on, isFalse);
    await close(t);
  });

  testWidgets('a window that never answers does not keep the person', (
    t,
  ) async {
    final mode = await open(t, window: (_) => Completer<void>().future);
    mode.toggle();
    await over(t, 3600);
    expect(mode.on, isTrue);
    expect(_curtain, findsNothing);
    await close(t);
  });

  testWidgets('no full screen: the mode is in the window and says so', (
    t,
  ) async {
    final mode = await open(
      t,
      window: (_) async => throw PlatformException(code: 'no'),
    );
    mode.toggle();
    await over(t, 1400);
    expect(mode.on, isTrue);
    expect(find.text('Не получилось открыть на весь экран'), findsOneWidget);
    await close(t);
  });

  testWidgets('«Reduce motion»: the same light, shorter', (t) async {
    final mode = await open(t, calm: true);
    mode.toggle();
    await over(t, 100);
    expect(_curtain, findsOneWidget);
    expect(mode.on, isFalse);
    await over(t, 460);
    expect(mode.on, isTrue);
    expect(_curtain, findsNothing);
    await close(t);
  });

  testWidgets('a second start with --tv switches the running app', (t) async {
    LaunchLinks.reset();
    addTearDown(LaunchLinks.reset);
    final mode = await open(t);
    Future<void> again(List<String> args) async {
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'app.kinolune/links',
        const StandardMethodCodec().encodeMethodCall(MethodCall('open', args)),
        (_) {},
      );
      await over(t, 1300);
    }

    await again(const []);
    expect(mode.on, isFalse);
    await again(const [kTvModeArgument]);
    expect(mode.on, isTrue);
    await again(const [kTvModeArgument]);
    expect(mode.on, isTrue, reason: 'not out again');
    await close(t);
  });
}
