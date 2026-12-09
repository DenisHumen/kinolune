// SPDX-License-Identifier: MPL-2.0
//
// DSN-039: the liquid bubble of the v2 segmented control (LiquidTabs). The
// shape of the travel (the leading edge first, the trailing edge after, the
// squash mid-way, the overshoot and the rest on the new tab, a longer
// stretch over more tabs), the frames of a switch in the widget, the
// cross-fade under «Уменьшить движение», the TV focus (D-pad moves the
// focus, not the bubble; OK picks), and the season tabs of a show page.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/episode_row.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/liquid_tabs.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Widget _harness(
  Widget child, {
  FormFactor ff = FormFactor.desktop,
  bool reduceMotion = false,
}) => FormFactorScope(
  formFactor: ff,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    theme: buildKinoluneTheme(ff),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: child!,
    ),
    home: Scaffold(body: Center(child: child)),
  ),
);

/// Five tabs, the first one selected.
class _Tabs extends StatefulWidget {
  const _Tabs();

  final tone = LiquidTone.accent;

  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  var _i = 0;

  @override
  Widget build(BuildContext context) => LiquidTabs(
    tone: widget.tone,
    children: [
      for (final (i, label) in const [
        'Home',
        'Following',
        'Browse',
        'Channels',
        'Search',
      ].indexed)
        LiquidTab(
          key: ValueKey('tab-$i'),
          label: label,
          selected: _i == i,
          onTap: () => setState(() => _i = i),
        ),
    ],
  );
}

LiquidTabsState _state(WidgetTester t) =>
    t.state<LiquidTabsState>(find.byType(LiquidTabs));

/// Rects equal up to rounding (layout in fractional pixels).
Matcher _at(Rect? r) => predicate<Rect>(
  (x) =>
      r != null &&
      (x.left - r.left).abs() < .01 &&
      (x.top - r.top).abs() < .01 &&
      (x.right - r.right).abs() < .01 &&
      (x.bottom - r.bottom).abs() < .01,
  'at $r',
);

Rect _bubble(WidgetTester t) {
  final f = _state(t).debugFrame;
  expect(f, hasLength(1));
  return f.single.$1;
}

void main() {
  group('LiquidBubble shape', () {
    const from = Rect.fromLTWH(0, 0, 100, 40);
    const to = Rect.fromLTWH(200, 0, 100, 40);

    test('the leading edge springs first, the trailing edge follows', () {
      final r = LiquidBubble.at(from, to, .06);
      // Moving right: the right edge has gone further than the left one.
      expect(r.right - from.right, greaterThan(r.left - from.left));
      expect(r.width, greaterThan(from.width));
      // Moving left: mirrored.
      final back = LiquidBubble.at(to, from, .06);
      expect(to.left - back.left, greaterThan(to.right - back.right));
    });

    test('it flattens while stretched and rests on the new tab', () {
      var minHeight = double.infinity;
      var maxRight = 0.0;
      for (var ms = 0; ms <= 1000; ms += 5) {
        final r = LiquidBubble.at(from, to, ms / 1000);
        minHeight = r.height < minHeight ? r.height : minHeight;
        maxRight = r.right > maxRight ? r.right : maxRight;
        // Centred on the line of the tabs.
        expect(r.center.dy, closeTo(20, .001));
      }
      expect(minHeight, lessThan(40 * (1 - LiquidBubble.squash / 2)));
      // The overshoot: the leading edge passes the tab and comes back.
      expect(maxRight, greaterThan(to.right + 4));
      final end = LiquidBubble.at(from, to, 1);
      expect(end.left, closeTo(to.left, .5));
      expect(end.right, closeTo(to.right, .5));
      expect(end.height, closeTo(to.height, .5));
    });

    test('a jump over more tabs stretches the drop further', () {
      double widest(int jumps) {
        var w = 0.0;
        for (var ms = 0; ms <= 600; ms += 5) {
          final r = LiquidBubble.at(from, to, ms / 1000, jumps: jumps);
          if (r.width > w) w = r.width;
        }
        return w;
      }

      expect(widest(3), greaterThan(widest(1) + 10));
    });

    test('never thinner than its own height', () {
      const narrow = Rect.fromLTWH(0, 0, 30, 40);
      for (var ms = 0; ms <= 1000; ms += 10) {
        final r = LiquidBubble.at(
          narrow,
          from.shift(const Offset(300, 0)),
          ms / 1000,
        );
        expect(r.width, greaterThanOrEqualTo(r.height - .001));
      }
    });
  });

  testWidgets('a switch: the drop travels from the old tab to the new one', (
    t,
  ) async {
    setSurface(t, const Size(900, 300));
    await t.pumpWidget(_harness(const _Tabs()));
    await t.pump();
    final s = _state(t);
    final tab0 = s.debugTabRect(0)!;
    final tab2 = s.debugTabRect(2)!;
    expect(_bubble(t), _at(tab0));

    await t.tap(find.byKey(const ValueKey('tab-2')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final mid = _bubble(t);
    // The leading (right) edge is on its way, the trailing one behind it.
    expect(mid.right, greaterThan(tab0.right + 20));
    expect(mid.left, lessThan(tab2.left - 20));
    expect(mid.height, lessThan(tab0.height));

    await t.pump(const Duration(milliseconds: 1000));
    expect(_bubble(t), _at(tab2));
    // The picked tab reads as selected.
    expect(
      t.getSemantics(find.bySemanticsLabel('Browse')),
      isSemantics(isSelected: true, label: 'Browse'),
    );
  });

  testWidgets('Reduce Motion: a cross-fade in place, no travel', (t) async {
    setSurface(t, const Size(900, 300));
    await t.pumpWidget(_harness(const _Tabs(), reduceMotion: true));
    await t.pump();
    final s = _state(t);
    final tab0 = s.debugTabRect(0)!;
    final tab3 = s.debugTabRect(3)!;

    await t.tap(find.byKey(const ValueKey('tab-3')));
    await t.pump();
    await t.pump(LiquidTabs.fade ~/ 2);
    final f = s.debugFrame;
    expect(f, hasLength(2));
    expect(f[0].$1, tab0);
    expect(f[1].$1, tab3);
    expect(f[0].$2, closeTo(.5, .1));
    expect(f[1].$2, closeTo(.5, .1));

    await t.pump(LiquidTabs.fade);
    expect(s.debugFrame, [(tab3, 1.0)]);
  });

  testWidgets('Reduce Motion: a second switch mid-fade does not pop', (
    t,
  ) async {
    setSurface(t, const Size(900, 300));
    await t.pumpWidget(_harness(const _Tabs(), reduceMotion: true));
    await t.pump();
    final s = _state(t);
    final tab0 = s.debugTabRect(0)!;
    final tab1 = s.debugTabRect(1)!;
    final tab2 = s.debugTabRect(2)!;

    // A → B, then B → C half-way through the fade.
    await t.tap(find.byKey(const ValueKey('tab-1')));
    await t.pump();
    await t.pump(LiquidTabs.fade ~/ 2);
    final mid = {for (final (r, o) in s.debugFrame) r: o};
    await t.tap(find.byKey(const ValueKey('tab-2')));
    await t.pump();
    // Right after the second tap every bubble is where it was: the half
    // faded A and B go on fading from there, C starts from nothing.
    final f = {for (final (r, o) in s.debugFrame) r: o};
    expect(f[tab0], closeTo(mid[tab0]!, .1));
    expect(f[tab1], closeTo(mid[tab1]!, .1));
    expect(f[tab2] ?? 0, lessThan(.1));
    for (final o in f.values) {
      expect(o, lessThan(.7));
    }

    await t.pump(LiquidTabs.fade * 2);
    expect(s.debugFrame, [(tab2, 1.0)]);
  });

  testWidgets('Reduce Motion: back to the fading tab picks it up', (t) async {
    setSurface(t, const Size(900, 300));
    await t.pumpWidget(_harness(const _Tabs(), reduceMotion: true));
    await t.pump();
    final s = _state(t);
    final tab0 = s.debugTabRect(0)!;
    final tab1 = s.debugTabRect(1)!;

    await t.tap(find.byKey(const ValueKey('tab-1')));
    await t.pump();
    await t.pump(LiquidTabs.fade ~/ 2);
    final mid = {for (final (r, o) in s.debugFrame) r: o};
    await t.tap(find.byKey(const ValueKey('tab-0')));
    await t.pump();
    final f = {for (final (r, o) in s.debugFrame) r: o};
    // A is still half there and grows back from it, B fades out from it.
    expect(f[tab0], closeTo(mid[tab0]!, .1));
    expect(f[tab1], closeTo(mid[tab1]!, .1));

    await t.pump(LiquidTabs.fade * 2);
    expect(s.debugFrame, [(tab0, 1.0)]);
  });

  testWidgets('TV: the D-pad moves the focus, OK moves the bubble', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(_harness(const _Tabs(), ff: FormFactor.tv));
    await t.pump();
    final s = _state(t);
    Focus.of(
      t.element(
        find.descendant(
          of: find.byKey(const ValueKey('tab-0')),
          matching: find.text('Home'),
        ),
      ),
    ).requestFocus();
    await settle(t, 3);

    await pressKey(t, LogicalKeyboardKey.arrowRight);
    expect(
      Focus.of(
        t.element(
          find.descendant(
            of: find.byKey(const ValueKey('tab-1')),
            matching: find.text('Following'),
          ),
        ),
      ).hasPrimaryFocus,
      isTrue,
    );
    // The focus alone leaves the bubble on the selected tab.
    expect(_bubble(t), _at(s.debugTabRect(0)));

    await pressKey(t, LogicalKeyboardKey.select);
    await t.pump(const Duration(milliseconds: 1000));
    expect(_bubble(t), _at(s.debugTabRect(1)));
  });

  testWidgets('the season tabs of a show are the liquid tabs', (t) async {
    setSurface(t, const Size(1440, 900));
    await t.pumpWidget(testApp(await demoServices(), section: Section.shows));
    await settle(t, 20);
    await t.tap(find.byType(PosterCard).first);
    await settle(t, 20);
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    final tabs = find.descendant(
      of: find.byType(SeasonTabs),
      matching: find.byType(LiquidTab),
    );
    expect(tabs, findsAtLeastNWidgets(2));
    expect(find.byKey(const ValueKey('season-tabs')), findsOneWidget);
    final s = _state(t);
    final selected = t
        .widgetList<LiquidTab>(tabs)
        .toList()
        .indexWhere((tab) => tab.selected);
    expect(_bubble(t), _at(s.debugTabRect(selected)));
    // Another season: the drop flows there.
    final other = selected == 0 ? 1 : 0;
    await t.ensureVisible(tabs.at(other));
    await settle(t, 3);
    await t.tap(tabs.at(other));
    await t.pump();
    await t.pump(const Duration(milliseconds: 1000));
    expect(_bubble(t), _at(s.debugTabRect(other)));
    expect(t.widget<LiquidTab>(tabs.at(other)).selected, isTrue);
  });
}
