// SPDX-License-Identifier: MPL-2.0
//
// UI-080: the fold of a half-open iPhone Duo and the panes beside it.

import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

const _portrait = Size(669, 951);
const _laptop = Rect.fromLTRB(0, 455, 669, 495);
const _book = Rect.fromLTRB(455, 0, 495, 669);

DisplayFeature _fold(
  Rect bounds, [
  DisplayFeatureState state = DisplayFeatureState.postureHalfOpened,
]) =>
    DisplayFeature(
      bounds: bounds,
      type: DisplayFeatureType.fold,
      state: state,
    );

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  static int made = 0;

  @override
  void initState() {
    super.initState();
    made++;
  }

  @override
  Widget build(BuildContext context) {
    size = MediaQuery.sizeOf(context);
    return const SizedBox.expand();
  }

  static Size? size;
}

void main() {
  test('a fold across the window has two sides', () {
    final f = PaFold.find([_fold(_laptop)], _portrait)!;
    expect(f.horizontal, isTrue);
    expect(f.first, const Rect.fromLTRB(0, 0, 669, 455));
    expect(f.second, const Rect.fromLTRB(0, 495, 669, 951));
    expect(f.at(const Offset(300, 100)), f.first);
    expect(f.at(const Offset(300, 474)), f.first);
    expect(f.at(const Offset(300, 476)), f.second);

    final b = PaFold.find([_fold(_book)], _portrait.flipped)!;
    expect(b.horizontal, isFalse);
    expect(b.first, const Rect.fromLTRB(0, 0, 455, 669));
    expect(b.second, const Rect.fromLTRB(495, 0, 951, 669));
    expect(b.at(const Offset(900, 10)), b.second);
  });

  test('a flat screen, a cutout and a strip aside are no fold', () {
    expect(PaFold.find(const [], _portrait), isNull);
    expect(
      PaFold.find([
        _fold(_laptop, DisplayFeatureState.postureFlat),
      ], _portrait),
      isNull,
    );
    expect(
      PaFold.find([
        const DisplayFeature(
          bounds: Rect.fromLTRB(300, 0, 340, 40),
          type: DisplayFeatureType.cutout,
          state: DisplayFeatureState.unknown,
        ),
      ], _portrait),
      isNull,
    );
    // In Split View the fold lies at the edge of the app.
    expect(
      PaFold.find([
        _fold(const Rect.fromLTRB(455, 0, 495, 669)),
      ], const Size(455, 669)),
      isNull,
    );
  });

  Future<void> pump(WidgetTester t, Size size, [Rect? fold]) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    t.view.displayFeatures = [if (fold != null) _fold(fold)];
    addTearDown(t.view.reset);
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: PaFoldPane(side: PaFoldSide.second, child: _Counter()),
      ),
    );
  }

  testWidgets('a pane moves beside the fold and keeps its state', (t) async {
    _CounterState.made = 0;
    await pump(t, _portrait);
    expect(t.getRect(find.byType(_Counter)), Offset.zero & _portrait);

    await pump(t, _portrait, _laptop);
    expect(
      t.getRect(find.byType(_Counter)),
      const Rect.fromLTRB(0, 495, 669, 951),
    );
    expect(_CounterState.size, const Size(669, 456));

    await pump(t, _portrait.flipped, _book);
    expect(
      t.getRect(find.byType(_Counter)),
      const Rect.fromLTRB(495, 0, 951, 669),
    );

    await pump(t, const Size(466, 678));
    expect(
      t.getRect(find.byType(_Counter)),
      const Rect.fromLTRB(0, 0, 466, 678),
    );
    expect(_CounterState.made, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'other systems keep the whole window',
    (t) async {
      await pump(t, _portrait, _laptop);
      expect(t.getRect(find.byType(_Counter)), Offset.zero & _portrait);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );
}
