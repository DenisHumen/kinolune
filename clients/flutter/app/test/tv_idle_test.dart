// SPDX-License-Identifier: MPL-2.0
//
// TV-003 «Idle dim»: on a TV, after 8 s without input what is not in focus
// fades to 0.6 and the focused element grows 2 % more; any key brings it
// back. Not on other devices, not before the first input, not while a
// player is open.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/tv_idle.dart';
import 'package:material_ui/material_ui.dart';

Widget _app(FormFactor ff, {double? focusScale}) => FormFactorScope(
  formFactor: ff,
  child: MaterialApp(
    localizationsDelegates: kLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: buildKinoluneTheme(ff),
    home: TvIdleWatcher(
      enabled: ff == FormFactor.tv,
      child: Scaffold(
        body: Row(
          children: [
            for (final id in ['a', 'b'])
              KFocusable(
                key: ValueKey('card-$id'),
                autofocus: id == 'a',
                focusScale: focusScale,
                onActivate: () {},
                builder: (_, _) => const SizedBox(width: 100, height: 100),
              ),
          ],
        ),
      ),
    ),
  ),
);

double _opacity(WidgetTester t, String id) => t
    .widget<TvIdleDim>(
      find.descendant(
        of: find.byKey(ValueKey('card-$id')),
        matching: find.byKey(const ValueKey('k-focusable-idle-dim')),
      ),
    )
    .opacity;

double _scale(WidgetTester t, String id) => t
    .widget<AnimatedScale>(
      find
          .descendant(
            of: find.byKey(ValueKey('card-$id')),
            matching: find.byType(AnimatedScale),
          )
          .first,
    )
    .scale;

void main() {
  tearDown(TvIdle.reset);

  testWidgets('TV: after 8 s idle the rest fades, a key wakes it', (t) async {
    await t.pumpWidget(_app(FormFactor.tv));
    await t.pump();
    // Nobody touched the remote yet: nothing dims.
    await t.pump(const Duration(seconds: 20));
    expect(TvIdle.idle.value, isFalse);

    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump(const Duration(seconds: 7));
    expect(TvIdle.idle.value, isFalse);
    final focusedBefore = _scale(t, 'a');
    await t.pump(const Duration(seconds: 2));
    expect(TvIdle.idle.value, isTrue);
    await t.pump(const Duration(seconds: 1));
    expect(_opacity(t, 'b'), tvIdleDimOpacity);
    expect(_opacity(t, 'a'), 1);
    expect(_scale(t, 'a'), closeTo(focusedBefore * tvIdleFocusBoost, 1e-9));

    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(TvIdle.idle.value, isFalse);
    expect(_opacity(t, 'b'), 1);
    await t.pumpWidget(const SizedBox());
  });

  // DSN-054: a row as wide as its panel would leave it.
  testWidgets('a flat row keeps its size when the TV is idle', (t) async {
    await t.pumpWidget(_app(FormFactor.tv, focusScale: 1));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump(const Duration(seconds: 10));
    expect(TvIdle.idle.value, isTrue);
    expect(_scale(t, 'a'), 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a computer never dims', (t) async {
    await t.pumpWidget(_app(FormFactor.desktop));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump(const Duration(seconds: 20));
    expect(TvIdle.idle.value, isFalse);
    expect(_opacity(t, 'b'), 1);
    await t.pumpWidget(const SizedBox());
  });
}
