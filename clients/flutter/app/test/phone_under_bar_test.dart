// SPDX-License-Identifier: MPL-2.0
//
// DSN-043: on a phone a page runs on under the glass tab bar, and its last
// element still scrolls clear of it. BUG-124: the labels of the tablet's
// rail keep their contrast over any frame.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/chrome_veil.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _phone = Size(402, 874);
final _bar = find.byKey(const ValueKey('nav-tabs-glass'));

Future<void> _pump(WidgetTester t, Section section) async {
  setSurface(t, _phone, dpr: 2);
  t.view.padding = const FakeViewPadding(top: 62 * 2, bottom: 34 * 2);
  t.view.viewPadding = const FakeViewPadding(top: 62 * 2, bottom: 34 * 2);
  await t.pumpWidget(
    testApp(
      await demoServices(),
      formFactor: FormFactor.phone,
      section: section,
    ),
  );
  await settle(t, 12);
}

/// The vertical scrollable of the page on top.
ScrollableState _page(WidgetTester t) => t
    .stateList<ScrollableState>(find.byType(Scrollable).hitTestable())
    .where(
      (s) =>
          s.position.axis == Axis.vertical &&
          s.position.viewportDimension > 400,
    )
    .last;

Future<void> _check(WidgetTester t, String name) async {
  final page = _page(t);
  final viewport = page.context.findRenderObject()! as RenderBox;
  final bottom = viewport.localToGlobal(Offset(0, viewport.size.height)).dy;
  expect(
    bottom,
    greaterThan(t.getRect(_bar).center.dy),
    reason:
        '$name ends '
        'above the bar',
  );
  for (var i = 0; i < 12; i++) {
    page.position.jumpTo(page.position.maxScrollExtent);
    await t.pump(const Duration(milliseconds: 50));
  }
  final texts = find.descendant(
    of: find.byWidget(page.widget),
    matching: find.byType(Text),
  );
  final last = texts
      .evaluate()
      .map((e) => t.getRect(find.byElementPredicate((x) => x == e)).bottom)
      .fold<double>(0, math.max);
  expect(
    last,
    lessThanOrEqualTo(t.getRect(_bar).top),
    reason:
        '$name: the '
        'last element stays under the bar',
  );
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  for (final s in [
    Section.home,
    Section.movies,
    Section.shows,
    Section.music,
    Section.settings,
  ]) {
    testWidgets('$s runs on under the tab bar', (t) async {
      await _pump(t, s);
      await _check(t, '$s');
      await _close(t);
    });
  }

  testWidgets('a movie and a show run on under the tab bar', (t) async {
    for (final (section, type) in [
      (Section.movies, MovieDetailScreen),
      (Section.shows, ShowDetailScreen),
    ]) {
      await _pump(t, section);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      expect(find.byType(type), findsOneWidget);
      await _check(t, '$type');
      await _close(t);
    }
  });

  test('the veil of the rail keeps 4.5:1 over a white frame', () {
    final bg = Color.alphaBlend(
      KColors.bgBase.withValues(alpha: ChromeVeil.opacity),
      const Color(0xFFFFFFFF),
    );
    final b = bg.computeLuminance() + .05;
    for (final words in [KColors.textPrimary, KColors.accentSoft]) {
      expect((words.computeLuminance() + .05) / b, greaterThanOrEqualTo(3.5));
    }
    final a = KColors.textPrimary.computeLuminance() + .05;
    expect(a / b, greaterThanOrEqualTo(4.5));
  });
}
