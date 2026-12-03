// SPDX-License-Identifier: MPL-2.0
//
// DSN-025: RollingCount takes its duration and curve from the motion tokens
// (`motion.count.roll`) and honours the app's own Reduce Motion setting.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/rolling_count.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

final _frame = find.byKey(const ValueKey('rolling-count-frame'));

Widget _host(
  int value, {
  PaMotionTokens tokens = PaMotionTokens.standard,
  bool appReduce = false,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(),
    child: PaMotionSettings(
      tokens: tokens,
      reduceMotion: appReduce,
      child: Center(
        child: RollingCount(
          value: value,
          format: (v) => '$v',
          style: const TextStyle(fontSize: 20),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('the roll lasts motion.count.roll', (tester) async {
    expect(rollingCountDuration, PaMotionTokens.standard.countRoll.duration);
    await tester.pumpWidget(_host(10));
    await tester.pumpWidget(_host(11));
    await tester.pump(rollingCountDuration - const Duration(milliseconds: 50));
    expect(_frame, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 51));
    await tester.pump();
    expect(_frame, findsNothing);
    expect(find.text('11'), findsOneWidget);
  });

  testWidgets('a substituted token set changes the roll, no code change', (
    tester,
  ) async {
    final slow = PaMotionTokens.standard.copyWith(
      countRoll: const PaTransition(
        duration: Duration(milliseconds: 2000),
        delay: Duration.zero,
        curve: Curves.linear,
      ),
    );
    await tester.pumpWidget(_host(10, tokens: slow));
    await tester.pumpWidget(_host(11, tokens: slow));
    await tester.pump(const Duration(milliseconds: 1900));
    expect(_frame, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 101));
    await tester.pump();
    expect(_frame, findsNothing);
  });

  testWidgets('the app Reduce Motion setting: the new value at once', (
    tester,
  ) async {
    await tester.pumpWidget(_host(10, appReduce: true));
    await tester.pumpWidget(_host(11, appReduce: true));
    expect(_frame, findsNothing);
    expect(find.text('11'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
