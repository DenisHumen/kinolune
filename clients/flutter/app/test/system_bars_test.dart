// SPDX-License-Identifier: MPL-2.0
//
// BUG-276: on an Android phone the app draws under the status and
// navigation bars and asks for bars without a colour; a TV and the other
// systems are left alone.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_bars.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  /// Every «edge to edge» the app asked the system for.
  List<Object?> modes(WidgetTester t) {
    final asked = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          asked.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    return asked;
  }

  final region = find.descendant(
    of: find.byType(AndroidSystemBars),
    matching: find.byWidgetPredicate(
      (w) =>
          w is AnnotatedRegion<SystemUiOverlayStyle> &&
          w.value == AndroidSystemBars.style,
    ),
  );

  testWidgets('Android phone: under the bars, no colour behind the clock', (
    t,
  ) async {
    final asked = modes(t);
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.phone),
    );
    await settle(t);
    expect(asked, ['SystemUiMode.edgeToEdge']);
    expect(region, findsOneWidget);
    final style = AndroidSystemBars.style;
    expect(style.statusBarColor!.a, 0);
    expect(style.systemNavigationBarColor!.a, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('three buttons get a dark shade, the gesture line none', (
    t,
  ) async {
    Future<SystemUiOverlayStyle> withBottom(double bottom) async {
      await t.pumpWidget(
        MediaQuery(
          data: MediaQueryData(viewPadding: EdgeInsets.only(bottom: bottom)),
          child: const AndroidSystemBars(child: SizedBox.expand()),
        ),
      );
      return t
          .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
          )
          .value;
    }

    expect(await withBottom(24), AndroidSystemBars.style);
    expect(await withBottom(48), AndroidSystemBars.buttonsStyle);
    expect(
      AndroidSystemBars.buttonsStyle.systemNavigationBarColor!.a,
      lessThan(1),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android TV: nothing is asked for', (t) async {
    final asked = modes(t);
    setSurface(t, const Size(1920, 1080));
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.tv),
    );
    await settle(t);
    expect(asked, isEmpty);
    expect(region, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('iPhone: nothing is asked for', (t) async {
    final asked = modes(t);
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.phone),
    );
    await settle(t);
    expect(asked, isEmpty);
    expect(region, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
