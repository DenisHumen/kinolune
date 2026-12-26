// SPDX-License-Identifier: MPL-2.0
//
// DSN-061: the four parts of the TV mode. The rim of the focus stands outside
// of what it is about and moves nothing; the white is only the focus; no part
// needs the frame of the mode or a service (the player draws them in an
// engine of its own); the numbers are the ones of docs/design/tv-mode.md 2.4.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/tv_mode/parts/tv_parts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassMode, PaMoonRing;

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
  return math.max(x, y) / math.min(x, y);
}

/// Bare: no app, no TvRoot, no services.
Widget _bare(Widget child) => MediaQuery(
  data: const MediaQueryData(size: Size(960, 540)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: child),
  ),
);

void main() {
  test('the text of the mode against what it stands on', () {
    const white = Color(0xffffffff);
    Color over(Color top, double alpha) =>
        Color.alphaBlend(top.withValues(alpha: alpha), white);
    final shade = over(TvColours.room, TvColours.pictureShade);
    final veil = over(TvColours.matte, TvColours.glassVeil);
    for (final (what, fg, bg, says) in [
      ('text on the room', TvColours.text, TvColours.room, 18.2),
      ('second on matte', TvColours.textSecond, TvColours.matte, 10.9),
      ('third on matte', TvColours.textThird, TvColours.matte, 6.3),
      ('on the focus', TvColours.onFocus, TvColours.focus, 18.2),
      ('second on the focus', TvColours.onFocusSecond, TvColours.focus, 10.3),
      ('second on a shaded picture', TvColours.textSecond, shade, 6.3),
      ('second on glass', TvColours.textSecond, veil, 5.4),
      ('text on a shaded card', TvColours.text, shade, 9.7),
      ('a caption', TvColours.textSecond, TvColours.captionCeiling, 5.3),
      ('second on the room', TvColours.textSecond, TvColours.room, 11.9),
      ('third on the room', TvColours.textThird, TvColours.room, 6.8),
    ]) {
      expect(_contrast(fg, bg), closeTo(says, .1), reason: what);
      expect(says, greaterThanOrEqualTo(4.5));
    }
  });

  // The gate of the design tokens checks the same pairs.
  test('every colour of a text is in contrast.pairs.json', () {
    final pairs =
        (jsonDecode(
              File('../../../design/tokens/contrast.pairs.json')
                  .readAsStringSync(),
            ) as Map)['pairs']
            as List;
    final tv = [
      for (final p in pairs.cast<Map<String, dynamic>>())
        if ((p['note'] as String? ?? '').startsWith('TV mode')) p,
    ];
    expect(tv, hasLength(11));
    String hex(Color c) =>
        '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}'
            .toUpperCase();
    final inks = {for (final p in tv) (p['fg'] as Map)['color'] as String};
    expect(inks, {
      for (final c in [
        TvColours.text,
        TvColours.textSecond,
        TvColours.textThird,
        TvColours.onFocus,
        TvColours.onFocusSecond,
      ])
        hex(c),
    });
  });

  testWidgets('the rim comes with the focus and moves nothing', (t) async {
    const box = ValueKey('card');
    Widget card(bool focused) => _bare(
      TvRim(
        focused: focused,
        radius: 8,
        child: const SizedBox(key: box, width: 205, height: 115.5),
      ),
    );
    await t.pumpWidget(card(false));
    final rest = t.getRect(find.byKey(box));
    double seen() =>
        t.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(seen(), 0);
    await t.pumpWidget(card(true));
    await t.pump(const Duration(seconds: 1));
    expect(seen(), 1);
    expect(t.getRect(find.byKey(box)), rest);
    // A dark gap of 3 px of the frame, then a line of 3.
    final rim = t.getRect(
      find.descendant(
        of: find.byType(AnimatedOpacity),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(rim, rest.inflate(3));
  });

  testWidgets('white is the focus and nothing else', (t) async {
    Future<Color> colour({bool focused = false, bool chosen = false}) async {
      await t.pumpWidget(
        _bare(
          TvMatte(
            focused: focused,
            chosen: chosen,
            child: const SizedBox(width: 100, height: 40),
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      final painted = t.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(TvMatte),
          matching: find.byType(DecoratedBox),
        ),
      );
      return (painted.decoration as BoxDecoration).color!;
    }

    expect(await colour(), TvColours.matte);
    final chosen = await colour(chosen: true);
    expect(chosen.computeLuminance(), lessThan(.1));
    expect(_contrast(TvColours.text, chosen), greaterThan(4.5));
    expect(await colour(focused: true), TvColours.focus);
    expect(TvMatte.ink(focused: true), TvColours.onFocus);
  });

  testWidgets('glass has a solid body where a film is outside of Flutter', (
    t,
  ) async {
    Future<PaGlass> glass(TvGlass of) async {
      await t.pumpWidget(_bare(of));
      return t.widget(find.byType(PaGlass));
    }

    const inside = SizedBox(width: 100, height: 40);
    final over = await glass(
      const TvGlass(place: TvGlassPlace.panel, child: inside),
    );
    expect(over.mode, isNull);
    final solid = await glass(
      const TvGlass(place: TvGlassPlace.panel, solid: true, child: inside),
    );
    expect(solid.mode, PaGlassMode.opaque);
    expect(solid.borderRadius, over.borderRadius, reason: 'the same shape');
    expect(t.getSize(find.byType(PaGlass)), const Size(100, 40));
  });

  testWidgets('the ring shows what was watched', (t) async {
    await t.pumpWidget(
      _bare(
        const TvRing(
          progress: .4,
          focused: true,
          child: SizedBox(width: 120, height: 33),
        ),
      ),
    );
    final ring = t.widget<PaMoonRing>(find.byType(PaMoonRing));
    expect(ring.progress, .4);
    expect(ring.active, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  test('sizes are half of the drawing', () {
    expect(tvPx(1920), 960);
    expect(KDensity.tv.type.body, tvPx(29));
  });
}
