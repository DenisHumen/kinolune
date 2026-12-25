// SPDX-License-Identifier: MPL-2.0
//
// DSN-053: the title, the line under it and the times of the timeline stand
// on the picture without a plate; over a pure white film they keep 4.5:1.
// The words are taken away and the picture behind them is measured.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart' show PaContrast;
import 'package:pa_player/pa_player.dart' hide PaTokens;
import 'package:pa_player/src/ui/tokens.dart';
import 'package:pa_player/testing.dart';

class _White extends FakePlayerEngine {
  _White() : super(loadedDuration: const Duration(minutes: 30));

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      const SizedBox.expand(child: ColoredBox(color: Color(0xFFFFFFFF)));
}

void main() {
  test('a tooltip of the player is a dark plate (DSN-054)', () {
    final look = PaTokens.theme.tooltipTheme;
    final plate = (look.decoration! as BoxDecoration).color!;
    expect(plate.computeLuminance(), lessThan(.2));
    expect(look.textStyle!.color!.computeLuminance(), greaterThan(.6));
  });

  for (final (name, size, tv) in const [
    ('computer', Size(1440, 900), false),
    ('phone', Size(390, 844), false),
    ('TV', Size(1920, 1080), true),
  ]) {
    testWidgets('words over a white film, $name', (t) async {
      t.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            home: PlayerScreen(
              request: const PlayRequest(
                uri: '/media/movie.mkv',
                title: 'Big Buck Bunny',
                startPositionMs: 60000,
              ),
              tvLayout: tv,
              onProgress: (_, _) {},
              engineFactory: ({bool video = true}) => _White(),
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 600));
      await t.pump(const Duration(milliseconds: 600));
      final title = t.getRect(find.byKey(const ValueKey('osd-title')));
      final ends = t.getRect(find.byKey(const ValueKey('osd-ends-at')));
      final time = t.getRect(find.text('1:00').first);
      final box =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final data = await t.runAsync(
        () async => (await box.toImage()).toByteData(),
      );
      Color at(Offset p) {
        final o = (p.dy.round() * size.width.round() + p.dx.round()) * 4;
        return Color.fromARGB(
          255,
          data!.getUint8(o),
          data.getUint8(o + 1),
          data.getUint8(o + 2),
        );
      }

      // Beside the words, clear of their own shadow: the shade is even
      // across the picture.
      final clear = size.width * .62;
      for (final (what, y) in [
        ('the title', title.bottom),
        ('the line under it', ends.bottom),
        ('the time', time.top),
      ]) {
        final x = what == 'the time' ? time.left - 3 : clear;
        final behind = at(Offset(x, y));
        final words = Color.alphaBlend(
          PaTokens.text.withValues(alpha: .88),
          behind,
        );
        expect(
          PaContrast.ratio(words, behind),
          greaterThanOrEqualTo(4.5),
          reason: '$what over $behind',
        );
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });
  }
}
