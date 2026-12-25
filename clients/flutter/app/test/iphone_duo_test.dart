// SPDX-License-Identifier: MPL-2.0
//
// UI-080: the foldable iPhone Duo — the small outer screen, the large inner
// one, half open, Split View, and the change between them while the app runs.
//
//     flutter test test/iphone_duo_test.dart

import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/rendering.dart'
    show GrowthDirection, ScrollDirection, SliverConstraints;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/anchored_grid.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _outer = Size(466, 678);
const _inner = Size(669, 951);
const _laptop = Rect.fromLTRB(0, 455, 669, 495);
const _book = Rect.fromLTRB(455, 0, 495, 669);

final _iOS = TargetPlatformVariant.only(TargetPlatform.iOS);

void _screen(WidgetTester t, Size size, {Rect? fold, double side = 0}) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.view.padding = FakeViewPadding(top: 24, left: side, bottom: 20);
  t.view.viewPadding = FakeViewPadding(top: 24, left: side, bottom: 20);
  t.view.displayFeatures = [
    if (fold != null)
      DisplayFeature(
        bounds: fold,
        type: DisplayFeatureType.fold,
        state: DisplayFeatureState.postureHalfOpened,
      ),
  ];
  addTearDown(t.view.reset);
}

Future<void> _open(WidgetTester t, Section section) async {
  await t.pumpWidget(
    testApp(
      await demoServices(),
      formFactor: FormFactor.phone,
      section: section,
    ),
  );
  await settle(t);
}

Future<void> _leave(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// A page of 60 numbered tiles under a header.
Widget _wall() => FormFactorScope(
  formFactor: FormFactor.phone,
  child: MaterialApp(
    home: Builder(
      builder: (context) {
        final d = KDensity.of(context);
        return CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 200)),
            SliverPadding(
              padding: d.pageSides,
              sliver: AnchoredSliverGrid(
                gridDelegate: CardGridDelegate(
                  foldGutter: d.foldGutter,
                  minItemWidth: 100,
                  mainSpacing: 10,
                  crossSpacing: 10,
                  artAspect: 1.5,
                  extraHeight: 20,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, i) => SizedBox.expand(key: ValueKey('tile-$i')),
                  childCount: 60,
                ),
              ),
            ),
          ],
        );
      },
    ),
  ),
);

/// The first tile whose row is on the screen.
int _firstTile(WidgetTester t) {
  for (var i = 0; i < 60; i++) {
    final f = find.byKey(ValueKey('tile-$i'));
    if (f.evaluate().isNotEmpty && t.getRect(f).bottom > 0) return i;
  }
  return -1;
}

void main() {
  setUpAll(loadAppFonts);

  for (final (name, size, fold) in [
    ('outer', _outer, null),
    ('outer on its side', _outer.flipped, null),
    ('inner', _inner, null),
    ('inner on its side', _inner.flipped, null),
    ('laptop', _inner, _laptop),
    ('book', _inner.flipped, _book),
    ('Split View', const Size(455, 669), null),
    ('Split View, upright', const Size(669, 455), null),
  ]) {
    testWidgets('$name: every section fits', (t) async {
      _screen(t, size, fold: fold, side: 59);
      for (final section in [
        Section.home,
        Section.movies,
        Section.shows,
        Section.music,
        Section.search,
        Section.settings,
      ]) {
        // An overflow fails the test by itself.
        await _open(t, section);
        expect(t.takeException(), isNull, reason: '$section');
        await _leave(t);
      }
    }, variant: _iOS);
  }

  testWidgets('typed text and the page stay when the device opens', (t) async {
    _screen(t, _outer);
    await _open(t, Section.search);
    final field = find.byType(TextField);
    await t.enterText(field, 'orbit');
    await settle(t, 6);
    expect(find.byKey(const ValueKey('search-best')), findsOneWidget);

    for (final (size, fold) in [
      (_inner, _laptop),
      (_inner, null),
      (_inner.flipped, _book),
      (_outer, null),
    ]) {
      _screen(t, size, fold: fold);
      await settle(t, 6);
      expect(t.widget<TextField>(field).controller?.text, 'orbit');
      expect(find.byKey(const ValueKey('search-best')), findsOneWidget);
      expect(
        t.state<AppShellState>(find.byType(AppShell)).section,
        Section.search,
      );
    }
    await _leave(t);
  }, variant: _iOS);

  testWidgets('the wall keeps its first row on both screens', (t) async {
    _screen(t, _outer);
    await t.pumpWidget(_wall());
    final position = t.state<ScrollableState>(find.byType(Scrollable)).position;
    position.jumpTo(1000);
    await t.pump();
    final first = _firstTile(t);
    expect(first, greaterThan(8));

    bool shown() {
      final r = t.getRect(find.byKey(ValueKey('tile-$first')));
      return r.top < 200 && r.bottom > 0;
    }

    for (final (size, fold) in [
      (_inner, null),
      (_inner.flipped, null),
      (_inner.flipped, _book),
      (_outer, null),
    ]) {
      _screen(t, size, fold: fold);
      await t.pump();
      await t.pump();
      expect(shown(), isTrue, reason: '$size $fold');
    }
    // The way back ends where it began.
    expect(position.pixels, closeTo(1000, 1));

    // Above the grid nothing moves.
    position.jumpTo(50);
    await t.pump();
    _screen(t, _inner);
    await t.pump();
    await t.pump();
    expect(position.pixels, 50);
  }, variant: _iOS);

  testWidgets('no poster lies under the fold of a book', (t) async {
    _screen(t, _inner.flipped, fold: _book, side: 59);
    await t.pumpWidget(_wall());
    var left = 0;
    var right = 0;
    for (var i = 0; i < 60; i++) {
      final f = find.byKey(ValueKey('tile-$i'));
      if (f.evaluate().isEmpty) continue;
      final r = t.getRect(f);
      if (i > 0 &&
          r.top != t.getRect(find.byKey(const ValueKey('tile-0'))).top) {
        break;
      }
      if (r.center.dx < _book.center.dx) {
        left++;
      } else {
        right++;
      }
      expect(r.overlaps(_book), isFalse, reason: 'tile $i at $r');
      expect(r.left, greaterThanOrEqualTo(59));
    }
    expect(left, greaterThan(0));
    expect(right, left);
  }, variant: _iOS);

  testWidgets('the tabs and the buttons keep off the fold', (t) async {
    _screen(t, _inner.flipped, fold: _book);
    await _open(t, Section.movies);
    Rect at(String name) => t.getRect(find.byKey(ValueKey('nav-$name')));
    for (final name in ['home', 'movies', 'shows', 'music']) {
      expect(at(name).left, greaterThanOrEqualTo(0), reason: name);
      expect(at(name).right, lessThanOrEqualTo(_book.left), reason: name);
    }
    for (final name in ['search', 'settings']) {
      expect(at(name).left, greaterThanOrEqualTo(_book.right), reason: name);
      expect(at(name).right, lessThanOrEqualTo(951), reason: name);
    }
    await _leave(t);
  }, variant: _iOS);

  testWidgets('text keeps clear of the camera at the side', (t) async {
    _screen(t, _outer, side: 59);
    late EdgeInsets page;
    await t.pumpWidget(
      FormFactorScope(
        formFactor: FormFactor.phone,
        child: Builder(
          builder: (context) {
            page = KDensity.of(context).pageInsets;
            return const SizedBox();
          },
        ),
      ),
    );
    final plain = KDensity.forFactor(FormFactor.phone).pageInsets;
    expect(page.left, plain.left + 59);
    expect(page.right, plain.right);
  }, variant: _iOS);

  testWidgets('an open sheet moves to the half in the hand and stays', (
    t,
  ) async {
    _screen(t, _inner);
    await t.pumpWidget(
      FormFactorScope(
        formFactor: FormFactor.phone,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showKSheet<void>(
                  context: context,
                  builder: (_) => const SizedBox(
                    key: ValueKey('sheet'),
                    height: 200,
                    width: double.infinity,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settle(t, 6);
    final sheet = find.byKey(const ValueKey('sheet'));
    expect(sheet, findsOneWidget);

    _screen(t, _inner, fold: _laptop);
    await settle(t, 4);
    expect(t.getRect(sheet).top, greaterThanOrEqualTo(_laptop.bottom));

    _screen(t, _inner.flipped, fold: _book);
    await settle(t, 4);
    expect(t.getRect(sheet).left, greaterThanOrEqualTo(_book.right));

    _screen(t, _outer);
    await settle(t, 4);
    expect(sheet, findsOneWidget);
    await _leave(t);
  }, variant: _iOS);

  test('without a fold the grid is what it was', () {
    SliverConstraints c(double width) => SliverConstraints(
      axisDirection: AxisDirection.down,
      growthDirection: GrowthDirection.forward,
      userScrollDirection: ScrollDirection.idle,
      scrollOffset: 0,
      precedingScrollExtent: 0,
      overlap: 0,
      remainingPaintExtent: 800,
      crossAxisExtent: width,
      crossAxisDirection: AxisDirection.right,
      viewportMainAxisExtent: 800,
      remainingCacheExtent: 800,
      cacheOrigin: 0,
    );
    CardGridDelegate grid(double? fold) => CardGridDelegate(
      foldGutter: fold,
      minItemWidth: 100,
      mainSpacing: 10,
      crossSpacing: 10,
      artAspect: 1,
      extraHeight: 0,
    );
    final plain = grid(null).getLayout(c(450));
    // Four columns of 105 px.
    expect(plain.getGeometryForChildIndex(3).crossAxisOffset, 345);
    expect(plain.getGeometryForChildIndex(4).scrollOffset, greaterThan(0));
    // Half open: two on either side of a 40 px strip.
    final folded = grid(40).getLayout(c(470));
    expect(folded.getGeometryForChildIndex(1).crossAxisOffset, 112.5);
    expect(folded.getGeometryForChildIndex(2).crossAxisOffset, 255);
    expect(folded.getGeometryForChildIndex(3).crossAxisOffset, 367.5);
    expect(folded.getGeometryForChildIndex(4).crossAxisOffset, 0);
    expect(grid(40).shouldRelayout(grid(null)), isTrue);
  });
}
