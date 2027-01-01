// SPDX-License-Identifier: MPL-2.0
//
// DSN-062 (docs/design/tv-mode.md 3.1): what there is to see in the large
// picture stands in the free window over the row, at every size of the
// interface, and is there from the first frame.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/tv_mode/home/tv_first_row.dart';
import 'package:kinolune/tv_mode/parts/tv_light.dart';
import 'package:kinolune/tv_mode/title/tv_raise.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// A grey picture with a chequered band from row [from] to row [to].
ByteData _pixels(int from, int to, {int w = 64, int h = 36}) {
  final b = ByteData(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = y >= from && y < to && (x + y).isEven ? 230 : 90;
      for (var c = 0; c < 3; c++) {
        b.setUint8((y * w + x) * 4 + c, v);
      }
      b.setUint8((y * w + x) * 4 + 3, 255);
    }
  }
  return b;
}

const _sizes = {
  100: Size(960, 540),
  115: Size(960 / 1.15, 540 / 1.15),
  130: Size(960 / 1.3, 540 / 1.3),
};

void main() {
  test('the band of details is found, an even picture has none', () {
    final band = TvSoftMap.bandOf(_pixels(20, 30), 64, 36)!;
    expect(band.top, closeTo(20 / 36, .06));
    expect(band.bottom, closeTo(30 / 36, .06));
    expect(TvSoftMap.bandOf(_pixels(0, 0), 64, 36), isNull);
  });

  for (final MapEntry(key: percent, value: size) in _sizes.entries) {
    test('at $percent % it comes over the row, or under the bar', () {
      final h = size.height;
      final row = TvFirstPlan(size).rowTop / h;
      final bar = 66 / h;
      expect(tvLift(null, size), 0);
      expect(tvLift((top: bar, bottom: row - .1), size), 0, reason: 'free');
      for (var top = 0.0; top < .8; top += .05) {
        for (var tall = .1; top + tall <= 1; tall += .1) {
          final band = (top: top, bottom: top + tall);
          final up = tvLift(band, size);
          expect(up, inInclusiveRange(0, tvRaiseSteps.last));
          if (up == 0) continue;
          final free = band.bottom - up <= row - 12 / h + 1e-9;
          final under = (band.top - up - bar).abs() < 1e-9;
          expect(free || under || up == tvRaiseSteps.last, isTrue);
          // Never under the bar because of the row.
          expect(band.top - up, greaterThanOrEqualTo(bar - 1e-9));
        }
      }
    });
  }

  testWidgets('known already it stands so from the first frame, and what the '
      'person raised is over it', (t) async {
    // One of the drawn ones that goes up by itself.
    late final String id;
    await t.runAsync(() async {
      for (var i = 0; i < 60; i++) {
        final map = await TvSoftMap.of('demo:x', 'lift-$i');
        final up = tvLift(map!.band, _sizes[100]!);
        if (up > .03 && up < .15) {
          id = 'lift-$i';
          return;
        }
      }
      fail('none of them goes up');
    });
    setSurface(t, _sizes[100]!);
    final s = await demoServices();
    final at = GlobalKey();
    await t.pumpWidget(
      Services(
        services: s,
        child: FormFactorScope(
          formFactor: FormFactor.tv,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(960, 540)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: TvRaised(
                id: id,
                url: 'demo:x',
                child: SizedBox.expand(key: at),
              ),
            ),
          ),
        ),
      ),
    );
    final lift = tvLift(TvSoftMap.peek('demo:x', id)!.band, _sizes[100]!);
    double top() => t.getTopLeft(find.byKey(at)).dy;
    expect(top(), closeTo(-lift * 540, .01));
    await s.tvMode.raise(id, 1);
    await settle(t, 20);
    expect(
      top(),
      closeTo(-(lift + tvRaiseSteps[1]).clamp(0, tvRaiseSteps.last) * 540, .01),
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
