// SPDX-License-Identifier: MPL-2.0
//
// DSN-058: the start screen appears only when the start is slow, never holds
// the app back and melts into it; Reduce Motion shows the still mark.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/start/start_screen.dart';
import 'package:kinolune/widgets/logo.dart';
import 'package:material_ui/material_ui.dart';

/// Lets the real picture loading finish inside the fake clock of a test.
Future<void> _load(WidgetTester tester) async {
  for (var i = 0; i < 40 && !StartScreen.shown; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

class _App extends StatefulWidget {
  const _App();

  static var starts = 0;

  @override
  State<_App> createState() => _AppState();
}

class _AppState extends State<_App> {
  var taps = 0;

  @override
  void initState() {
    super.initState();
    _App.starts++;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => taps++),
      child: Center(child: Text('taps $taps')),
    ),
  );
}

void main() {
  tearDown(StartScreen.dismiss);

  testWidgets('a quick start never sees it', (tester) async {
    var runs = 0;
    StartScreen.arm(run: (_) => runs++);
    await tester.pump(const Duration(milliseconds: 399));
    const app = _App();
    expect(StartScreen.over(app), same(app));
    await tester.pump(const Duration(seconds: 2));
    await _load(tester);
    expect(runs, 0);
  });

  testWidgets('a slow start shows the mark, the app takes over at once', (
    tester,
  ) async {
    _App.starts = 0;
    Widget? shown;
    StartScreen.arm(run: (w) => shown = w);
    await tester.pump(StartScreen.patience);
    await _load(tester);
    expect(shown, isA<StartMark>());
    await tester.pumpWidget(shown!);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ShaderMask), findsOneWidget, reason: 'the light runs');
    expect(
      tester.getCenter(find.byType(Image).first),
      tester.getCenter(find.byType(StartMark)),
    );

    await tester.pumpWidget(StartScreen.over(const _App()));
    // The first frame: the app is there and works while the mark still melts.
    expect(find.byType(StartMark), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pump();
    expect(find.text('taps 1'), findsOneWidget);
    await tester.pump(StartScreen.melt);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byType(StartMark), findsNothing);
    expect(find.text('taps 1'), findsOneWidget, reason: 'the state is kept');
    expect(_App.starts, 1);
  });

  testWidgets('the mark stays until the first screen has its content', (
    tester,
  ) async {
    Widget? shown;
    StartScreen.arm(run: (w) => shown = w);
    await tester.pump(StartScreen.patience);
    await _load(tester);
    await tester.pumpWidget(shown!);
    final ready = Completer<void>();
    await tester.pumpWidget(
      StartScreen.over(const _App(), ready: ready.future),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(StartMark), findsOneWidget);
    // Nobody presses what is not seen yet.
    await tester.tapAt(const Offset(20, 20));
    await tester.pump();
    expect(find.text('taps 0'), findsOneWidget);
    ready.complete();
    await tester.pump();
    await tester.pump();
    await tester.tapAt(const Offset(20, 20));
    await tester.pump();
    expect(find.text('taps 1'), findsOneWidget);
    await tester.pump(StartScreen.melt);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byType(StartMark), findsNothing);
  });

  testWidgets(
    'Kinolune OS: at once, the moon of the boot screen in its place',
    (tester) async {
      StartScreen.afterBoot = true;
      addTearDown(() => StartScreen.afterBoot = false);
      addTearDown(tester.view.reset);
      Widget? shown;
      StartScreen.arm(run: (w) => shown = w);
      await tester.pump(const Duration(milliseconds: 1));
      await _load(tester);
      // Pixels of the screen, whatever the scale of the interface is. The moon
      // is 388 of the 480 pixels of its picture, on the boot screen 200 or 400.
      for (final (size, ratio, moon) in [
        (const Size(1920, 1080), 1.0, 200),
        (const Size(3840, 2160), 2.0, 400),
        (const Size(3840, 2160), 1.0, 400),
        (const Size(1024, 768), 1.0, 200),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = ratio;
        await tester.pumpWidget(shown!);
        final box = tester.getRect(find.byType(Image).first);
        expect(box.width * ratio * 388 / 480, closeTo(moon, 1));
        expect(box.center.dx * ratio, closeTo(size.width / 2, .5));
        expect(box.center.dy * ratio, closeTo(size.height * 500 / 1080, .5));
      }
    },
  );

  testWidgets('an error screen is not covered later', (tester) async {
    var runs = 0;
    StartScreen.arm(run: (_) => runs++);
    await tester.pump(const Duration(milliseconds: 100));
    StartScreen.dismiss();
    await tester.pump(const Duration(seconds: 1));
    await _load(tester);
    expect(runs, 0);
  });

  testWidgets('Reduce Motion: the mark stands still', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(const StartMark());
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ShaderMask), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the light runs once and rests', (tester) async {
    await tester.pumpWidget(const StartMark());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ShaderMask), findsOneWidget);
    await tester.pump(StartMark.run);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byType(ShaderMask), findsNothing);
    // It does not start again, however long the start takes.
    await tester.pump(const Duration(seconds: 20));
    expect(find.byType(ShaderMask), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the mark: glass when large, silver when small, dark on light', (
    tester,
  ) async {
    Future<void> show(double size, Brightness b) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: b),
        home: KinoluneLogo(size: size, showName: false),
      ),
    );
    String? picture() {
      final f = find.byType(Image);
      if (f.evaluate().isEmpty) return null;
      final image = tester.widget<Image>(f).image as AssetImage;
      return image.assetName;
    }

    await show(56, Brightness.dark);
    expect(picture(), 'assets/brand/glass.png');
    await tester.pumpWidget(const SizedBox());
    await show(56, Brightness.light);
    expect(picture(), 'assets/brand/glass-light.png');
    await tester.pumpWidget(const SizedBox());
    await show(22, Brightness.dark);
    expect(picture(), isNull);
  });

  test('every picture has its 2x and 3x', () {
    for (final name in ['glass', 'glass-light', 'start', 'line']) {
      for (final d in ['', '2.0x/', '3.0x/']) {
        expect(File('assets/brand/$d$name.png').existsSync(), isTrue);
      }
    }
  });
}
