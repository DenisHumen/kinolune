// SPDX-License-Identifier: MPL-2.0
//
// DSN-062 (docs/design/tv-mode.md 3.3): two sharp pictures never show through
// each other; a walk along a row is one going out and one coming up, however
// fast it is, and its light never flashes.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/tv_mode/parts/tv_light.dart';
import 'package:material_ui/material_ui.dart';

const _ms = Duration(milliseconds: 1);

Future<TvSoftMap> _map(double light) async {
  final recorder = ui.PictureRecorder();
  final v = (255 * light).round();
  Canvas(recorder).drawColor(Color.fromARGB(255, v, v, v), BlendMode.src);
  return TvSoftMap(await recorder.endRecording().toImage(8, 4), light);
}

void main() {
  late Map<String, TvSoftMap> maps;

  Widget host(String id, {bool still = false}) => MediaQuery(
    data: MediaQueryData(size: const Size(960, 540), disableAnimations: still),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: TvLargePicture(
        id: id,
        url: null,
        seed: id,
        softOf: (id) => Future.value(maps[id]),
        child: Text('picture $id'),
      ),
    ),
  );

  TvLargePictureState state(WidgetTester t) =>
      t.state(find.byType(TvLargePicture));

  setUp(() async {
    maps = {for (var i = 0; i < 12; i++) '$i': await _map(i.isEven ? .02 : .9)};
  });

  testWidgets('one step: the old one is out before the new one comes', (
    t,
  ) async {
    await t.pumpWidget(host('0'));
    await t.pump();
    expect(state(t).sharp, 1);
    await t.pumpWidget(host('1'));
    var last = 1.0;
    var changed = false;
    for (var i = 0; i < 40; i++) {
      await t.pump(_ms * 10);
      final s = state(t);
      if (s.sharpOf == '0') {
        expect(changed, isFalse);
        expect(s.sharp, lessThanOrEqualTo(last));
      } else {
        // It began from nothing.
        if (!changed) expect(s.sharp, lessThan(.12));
        changed = true;
      }
      // Never two of them in the tree.
      expect(find.textContaining('picture'), findsOneWidget);
      last = s.sharp;
    }
    expect(state(t).sharpOf, '1');
    expect(state(t).sharp, 1);
    expect(state(t).light, closeTo(.54, .01));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the light answers in the first frames and is there by 260 ms', (
    t,
  ) async {
    await t.pumpWidget(host('0'));
    await t.pump();
    await t.pumpWidget(host('1'));
    await t.pump(_ms * 16);
    await t.pump(_ms * 32);
    expect(state(t).light, greaterThan(.021));
    for (var i = 0; i < 30; i++) {
      await t.pump(_ms * 16);
    }
    expect(state(t).light, closeTo(.54, .01));
    await t.pumpWidget(const SizedBox());
  });

  for (final perSecond in [3, 4, 6]) {
    testWidgets('a walk of $perSecond steps a second does not pulse', (
      t,
    ) async {
      await t.pumpWidget(host('0'));
      await t.pump();
      final step = 1000 ~/ perSecond;
      var rises = 0;
      var rising = false;
      var sharp = 1.0;
      var light = state(t).light;
      Future<void> frames(int ms, {required bool walking}) async {
        for (var at = 0; at < ms; at += 10) {
          await t.pump(_ms * 10);
          final s = state(t);
          final up = s.sharp > sharp + 1e-6;
          if (up && !rising) rises++;
          rising = up;
          sharp = s.sharp;
          if (walking) {
            expect(
              (s.light - light).abs(),
              lessThanOrEqualTo(TvLargePicture.calm * .01 + 1e-6),
              reason: 'no flash',
            );
          }
          light = s.light;
        }
      }

      await t.pumpWidget(host('1'));
      await frames(step, walking: false);
      for (var i = 2; i < 10; i++) {
        await t.pumpWidget(host('$i'));
        await frames(step, walking: true);
      }
      // The first step may have begun to come up; nothing of the walk did.
      expect(rises, lessThanOrEqualTo(1));
      expect(state(t).sharp, 0);
      final before = rises;
      await frames(700, walking: false);
      expect(rises, before + 1, reason: 'one coming up at its end');
      expect(state(t).sharpOf, '9');
      expect(state(t).sharp, 1);
      expect(find.text('picture 9'), findsOneWidget);
      expect(state(t).light, closeTo(.54, .02));
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('slow steps are pictures: each one is seen', (t) async {
    await t.pumpWidget(host('0'));
    await t.pump();
    for (var i = 1; i < 5; i++) {
      await t.pumpWidget(host('$i'));
      for (var at = 0; at < 600; at += 20) {
        await t.pump(_ms * 20);
      }
      expect(state(t).sharpOf, '$i');
      expect(state(t).sharp, 1);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Reduce motion: the next picture at once', (t) async {
    await t.pumpWidget(host('0', still: true));
    await t.pump();
    await t.pumpWidget(host('1', still: true));
    await t.pump();
    expect(find.text('picture 1'), findsOneWidget);
    expect(state(t).sharp, 1);
    expect(state(t).light, closeTo(.54, 1e-9));
    expect(t.binding.hasScheduledFrame, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the same picture of another film stands', (t) async {
    await t.pumpWidget(host('0'));
    await t.pump();
    await t.pumpWidget(host('0'));
    await t.pump(_ms * 100);
    expect(state(t).sharp, 1);
    await t.pumpWidget(const SizedBox());
  });

  test(
    'a bright picture keeps 35 % of white, never less than 60 % of itself',
    () {
      final image = maps['0']!.image;
      double kept(double light) => TvSoftMap(image, light).kept;
      expect(kept(.1), 1);
      expect(kept(.35), 1);
      expect(kept(.5), closeTo(.7, 1e-9));
      expect(kept(.95), .6);
    },
  );

  for (final (name, ff, seed, veiled) in [
    ('a bright one on a TV', FormFactor.tv, '1', true),
    ('a dark one on a TV', FormFactor.tv, '0', false),
    ('a bright one on a computer', FormFactor.desktop, '1', false),
  ]) {
    testWidgets('$name: ${veiled ? 'dimmed' : 'as it is'}', (t) async {
      await t.pumpWidget(
        FormFactorScope(
          formFactor: ff,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: TvTamed(
              url: null,
              seed: seed,
              softOf: (id) => Future.value(maps[id]),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await t.pump();
      final box = t.widget<DecoratedBox>(find.byType(DecoratedBox));
      final veil = (box.decoration as BoxDecoration).color;
      // Black over it leaves 60 % of its light.
      veiled
          ? expect(math.pow(1 - veil!.a, 2.2), closeTo(.6, .01))
          : expect(veil, isNull);
    });
  }

  testWidgets('the soft light of drawn art: its colour, no black, kept', (
    t,
  ) async {
    await t.runAsync(() async {
      final map = (await TvSoftMap.of(null, 'Heat'))!;
      expect((map.image.width, map.image.height), (480, 270));
      expect(map.light, inExclusiveRange(.002, .9));
      expect(await TvSoftMap.of(null, 'Heat'), same(map));
      expect(await TvSoftMap.of('/nowhere/at/all.jpg', 'Heat'), isNull);
    });
  });
}
