// SPDX-License-Identifier: MPL-2.0
//
// TV-003: the TV density (01 §4.2–4.4). Golden images of the cards and
// buttons at rest, in focus and dimmed after 8 s without the remote, drawn
// as a 1080p TV draws them; and the numbers behind them: the focus scale,
// room for it between neighbours, the grid, the safe area, the type, and
// the same layout on a 1080p and a 4K TV. Linux draws the images:
//   flutter test --update-goldens test/tv_density_golden_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/tv_idle.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Android TV lays out 960×540 dp whatever the panel is.
const _tv = Size(960, 540);
const _dpr1080 = 2.0;
const _dpr4k = 4.0;

const _board = ValueKey('tv-density-board');

/// A row of 16:9 cards over a row of buttons.
Widget _app({String? focused}) => FormFactorScope(
  formFactor: FormFactor.tv,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    theme: buildKinoluneTheme(FormFactor.tv),
    home: TvIdleWatcher(
      enabled: true,
      child: Builder(
        builder: (context) {
          final d = KDensity.of(context);
          return Scaffold(
            backgroundColor: KColors.bgBase,
            body: RepaintBoundary(
              key: _board,
              child: ColoredBox(
                color: KColors.bgBase,
                child: Padding(
                  padding: d.pageInsets,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Row(
                        children: [
                          for (final id in ['a', 'b', 'c'])
                            Padding(
                              padding: EdgeInsets.only(right: d.gap),
                              child: LandscapeCard(
                                key: ValueKey('card-$id'),
                                seed: 'density-$id',
                                imageUrl: '${kDemoArtScheme}density-$id',
                                width: d.landscapeWidth,
                                title: 'Big Buck Bunny',
                                subtitle: '2008',
                                autofocus: focused == 'card-$id',
                                onTap: () {},
                              ),
                            ),
                        ],
                      ),
                      Row(
                        children: [
                          for (final id in ['a', 'b', 'c'])
                            Padding(
                              padding: EdgeInsets.only(right: d.gap),
                              child: KButton(
                                key: ValueKey('button-$id'),
                                label: 'Play',
                                icon: Icons.play_arrow_rounded,
                                primary: id == 'a',
                                autofocus: focused == 'button-$id',
                                onPressed: () {},
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  ),
);

/// The whole poster grid of Movies on a TV of [dpr].
Future<List<Rect>> _movies(WidgetTester t, double dpr) async {
  setSurface(t, _tv, dpr: dpr);
  final services = await demoServices();
  await t.pumpWidget(
    testApp(services, formFactor: FormFactor.tv, section: Section.movies),
  );
  await settle(t, 20);
  final posters = find.byType(PosterCard);
  final rects = [
    for (var i = 0; i < posters.evaluate().length; i++)
      t.getRect(posters.at(i)),
  ];
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
  return rects;
}

void main() {
  setUp(resetImageCache);
  tearDown(TvIdle.reset);

  for (final (name, focused) in [
    ('rest', null),
    ('card_focused', 'card-b'),
    ('button_focused', 'button-b'),
  ]) {
    testWidgets('cards and buttons: $name', (t) async {
      setSurface(t, _tv, dpr: _dpr1080);
      await t.pumpWidget(_app(focused: focused));
      await settle(t);
      await loadImages(t);
      await expectLater(
        find.byKey(_board),
        matchesGoldenFile('goldens/tv_density_$name.png'),
      );
    });
  }

  testWidgets('cards and buttons: idle', (t) async {
    setSurface(t, _tv, dpr: _dpr1080);
    await t.pumpWidget(_app(focused: 'card-b'));
    await settle(t);
    await loadImages(t);
    // Any key starts the count; it does not move the focus.
    await t.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump(const Duration(seconds: 9));
    await settle(t);
    expect(TvIdle.idle.value, isTrue);
    // The caption fades with its card and stays under the one in focus.
    expect(
      [
        for (final id in ['a', 'b', 'c'])
          t
              .widget<TvIdleDim>(
                find.descendant(
                  of: find.descendant(
                    of: find.byKey(ValueKey('card-$id')),
                    matching: find.byType(TvIdleCaption),
                  ),
                  matching: find.byType(TvIdleDim),
                ),
              )
              .opacity,
      ],
      [tvIdleDimOpacity, 1, tvIdleDimOpacity],
    );
    await expectLater(
      find.byKey(_board),
      matchesGoldenFile('goldens/tv_density_idle.png'),
    );
    await t.pumpWidget(const SizedBox());
  });

  test('the focus scale: poster 1.10, 16:9 1.08, button 1.05', () {
    final d = KDensity.tv;
    expect(d.focusScalePoster, 1.10);
    expect(d.focusScaleCard, 1.08);
    expect(d.focusScaleButton, 1.05);
  });

  test('a card in focus, idle too, does not reach its neighbour', () {
    final d = KDensity.tv;
    for (final (width, scale) in [
      (d.posterWidth, d.focusScalePoster),
      (d.landscapeWidth, d.focusScaleCard),
    ]) {
      final grown = width * (scale * tvIdleFocusBoost - 1) / 2;
      expect(grown, lessThan(d.gap), reason: '$width dp');
    }
  });

  test('gap, safe area and type of a 1080p TV', () {
    final d = KDensity.tv;
    // The tokens are pixels of 1920×1080, the layout is half of that.
    expect(d.gap * _dpr1080, 40);
    expect(d.pageInsets.left * _dpr1080, 80);
    expect(d.pageInsets.right * _dpr1080, 80);
    expect(d.pageInsets.bottom * _dpr1080, 60);
    // Nothing smaller than the 23 px of tvOS.
    for (final size in [d.type.body, d.type.callout, d.type.caption]) {
      expect(size * _dpr1080, greaterThanOrEqualTo(23));
    }
  });

  testWidgets('Movies: 5–8 columns inside the safe area, 1080p and 4K alike', (
    t,
  ) async {
    final hd = await _movies(t, _dpr1080);
    final uhd = await _movies(t, _dpr4k);
    expect(hd, isNotEmpty);
    expect(uhd, hd);
    final row = hd.where((r) => r.top == hd.first.top).toList()
      ..sort((a, b) => a.left.compareTo(b.left));
    expect(row.length, inInclusiveRange(5, 8));
    final d = KDensity.tv;
    expect(row.first.left, greaterThanOrEqualTo(d.pageInsets.left - .01));
    expect(
      row.last.right,
      lessThanOrEqualTo(_tv.width - d.pageInsets.right + .01),
    );
    for (var i = 1; i < row.length; i++) {
      expect(row[i].left - row[i - 1].right, closeTo(d.gap, 1));
    }
  });
}
