// SPDX-License-Identifier: MPL-2.0
//
// UI-081: an iPad as a computer. The focus ring after a key and not after a
// touch, the quick look and Back of a hardware keyboard, the pointer's menu,
// and the page below the buttons of the window.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/window_controls.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaSpectralDecoration;

import 'support/test_app.dart';

const _pad = Size(1180, 820);
final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);

/// How much of the ring is drawn, 0 to 1.
double _ring(WidgetTester t) {
  final box = t.widget<AnimatedContainer>(
    find
        .descendant(
          of: find.byType(KFocusable),
          matching: find.byType(AnimatedContainer),
        )
        .first,
  );
  return (box.foregroundDecoration! as PaSpectralDecoration).opacity;
}

Widget _button(FocusNode node) => FormFactorScope(
  formFactor: FormFactor.phone,
  child: MaterialApp(
    theme: buildKinoluneTheme(FormFactor.phone),
    home: KeepFocusVisible(
      child: Scaffold(
        body: Center(
          child: KFocusable(
            focusNode: node,
            onActivate: () {},
            builder: (_, _) => const SizedBox(width: 120, height: 80),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _open(WidgetTester t) async {
  setSurface(t, _pad);
  await t.pumpWidget(
    testApp(
      await demoServices(),
      formFactor: FormFactor.phone,
      section: Section.shows,
    ),
  );
  await settle(t);
  await t.ensureVisible(find.byType(PosterCard).first);
  await settle(t, 3);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the ring comes with a key and goes with a touch', (t) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await t.pumpWidget(_button(node));
    node.requestFocus();
    await t.pump();
    expect(_ring(t), 0);

    // ⌘ alone shows the shortcuts, it moves nothing.
    await t.sendKeyEvent(LogicalKeyboardKey.metaLeft);
    await t.pump();
    expect(_ring(t), 0);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(node.hasFocus, isTrue);
    expect(_ring(t), greaterThan(.5));

    await t.tapAt(const Offset(5, 5));
    await t.pump();
    expect(_ring(t), 0);
  }, variant: _ios);

  testWidgets('Android keeps no ring on a touch screen', (t) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await t.pumpWidget(_button(node));
    node.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(_ring(t), 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Space on the poster under the pointer: the quick look', (
    t,
  ) async {
    await _open(t);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(t.getCenter(find.byType(PosterCard).first));
    await settle(t, 3);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t, 6);
    expect(find.byKey(const ValueKey('quick-look')), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(find.byKey(const ValueKey('quick-look')), findsNothing);
    await _close(t);
  }, variant: _ios);

  testWidgets('Escape leaves the page of a show', (t) async {
    await _open(t);
    await t.tap(find.byType(PosterCard).first);
    await settle(t, 20);
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 20);
    expect(find.byType(ShowDetailScreen), findsNothing);
    await _close(t);
  }, variant: _ios);

  testWidgets('the secondary click opens the menu of the card', (t) async {
    await _open(t);
    await t.tapAt(
      t.getCenter(find.byType(PosterCard).first),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await settle(t, 8);
    expect(
      find.byKey(const ValueKey('long-press-menu-barrier')),
      findsOneWidget,
    );
    await _close(t);
  }, variant: _ios);

  group('the buttons of the window', () {
    Future<EdgeInsets> padding(WidgetTester t, {required Object? top}) async {
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(
        windowControlsChannel,
        (c) async => c.method == 'get' ? top : null,
      );
      addTearDown(
        () => m.setMockMethodCallHandler(windowControlsChannel, null),
      );
      late EdgeInsets got;
      await t.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.only(top: 24)),
          child: WindowControlsPadding(
            supported: true,
            child: Builder(
              builder: (context) {
                got = MediaQuery.paddingOf(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump();
      return got;
    }

    testWidgets('push the page down', (t) async {
      expect((await padding(t, top: 52.0)).top, 52);
    });

    testWidgets('a window that fills the screen keeps its safe area', (
      t,
    ) async {
      expect((await padding(t, top: 0.0)).top, 24);
    });

    testWidgets('a resized window says so', (t) async {
      await padding(t, top: 24.0);
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        windowControlsChannel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('changed', 60.0),
        ),
        (_) {},
      );
      await t.pump();
      final context = t.element(find.byType(SizedBox));
      expect(MediaQuery.paddingOf(context).top, 60);
    });
  });
}
