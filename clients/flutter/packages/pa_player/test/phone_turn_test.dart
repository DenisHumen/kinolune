// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';

const _side = [
  'DeviceOrientation.landscapeLeft',
  'DeviceOrientation.landscapeRight',
];
const _upright = ['DeviceOrientation.portraitUp'];
const _any = <String>[];
const _standing = Size(390, 844);
const _lying = Size(844, 390);

void main() {
  late List<List<Object?>> asked;

  setUp(() {
    asked = [];
  });

  void listen(WidgetTester t) {
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemChrome.setPreferredOrientations') {
        asked.add(c.arguments as List<Object?>);
      }
      return null;
    });
    addTearDown(
      () => m.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  testWidgets('BUG-737: an iPhone that stood stands again after the film', (
    t,
  ) async {
    listen(t);
    PhoneTurn.hold(PhoneTurn.onSide, _standing);
    PhoneTurn.release();
    // Asked to stand while only its sides are allowed, iOS would refuse.
    expect(asked, [_side, _any]);
    await t.pump(PhoneTurn.learn);
    expect(asked, [_side, _any, _upright]);
    await t.pump(PhoneTurn.settle);
    expect(asked, [_side, _any, _upright, _any]);

    // Nobody holds it: nothing to give back.
    PhoneTurn.release();
    await t.pump(PhoneTurn.settle);
    expect(asked, hasLength(4));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('BUG-737: an iPhone that lay on its side is left there', (
    t,
  ) async {
    listen(t);
    PhoneTurn.hold(PhoneTurn.upright, _lying);
    PhoneTurn.release();
    expect(asked, [_upright, _any]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('BUG-737: the next film is not turned back by the one before', (
    t,
  ) async {
    listen(t);
    PhoneTurn.hold(PhoneTurn.onSide, _standing);
    PhoneTurn.release();
    await t.pump(PhoneTurn.learn);
    // Still on its side: the window has not turned yet.
    PhoneTurn.hold(PhoneTurn.onSide, _lying);
    await t.pump(PhoneTurn.settle * 2);
    expect(asked, [_side, _any, _upright, _side]);
    asked.clear();
    PhoneTurn.release();
    await t.pump(PhoneTurn.learn);
    await t.pump(PhoneTurn.settle);
    expect(asked, [_any, _upright, _any]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('BUG-737: Android turns back by itself', (t) async {
    listen(t);
    PhoneTurn.hold(PhoneTurn.onSide, _standing);
    PhoneTurn.release();
    expect(asked, [_side, _any]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
