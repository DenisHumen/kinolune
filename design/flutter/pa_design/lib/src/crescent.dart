// SPDX-License-Identifier: MPL-2.0
//
// The crescent of clear dark glass with the play sign beside it (DSN-053):
// the mark of Kinolune as an object. Rare: an empty page that waits for the
// user, the first run. The body is almost black; what is seen are its edges,
// where white light gathers and comes apart into colours at both sides. It
// stands still and is drawn once.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'spectral.dart';
import 'tokens.g.dart';

/// The glass crescent, [size] tall and wide. Decoration: a screen reader
/// skips it.
class PaCrescent extends StatelessWidget {
  /// The crescent.
  const PaCrescent({super.key, required this.size});

  /// Side of its square.
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: RepaintBoundary(
          child: CustomPaint(
            size: Size.square(size),
            painter: _CrescentPainter(
              quiet: PaSpectralDecoration.quietOf(context),
              dark: PaSpectralDecoration.darkOf(context),
            ),
          ),
        ),
      );
}

class _CrescentPainter extends CustomPainter {
  const _CrescentPainter({required this.quiet, required this.dark});

  final bool quiet;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    canvas
      ..save()
      ..translate((size.width - s) / 2, (size.height - s) / 2);
    final moon =
        Rect.fromCircle(center: Offset(s * .46, s * .52), radius: s * .42);
    final bite =
        Rect.fromCircle(center: Offset(s * .64, s * .42), radius: s * .36);
    final crescent = Path.combine(
      PathOperation.difference,
      Path()..addOval(moon),
      Path()..addOval(bite),
    );
    final play = _play(Offset(s * .72, s * .42), s * .135);
    for (final (shape, from, to) in [
      (crescent, Offset(0, s * .1), Offset(s * .5, s)),
      (play, Offset(s * .62, s * .28), Offset(s * .8, s * .56)),
    ]) {
      canvas.drawPath(
        shape,
        Paint()
          ..shader = ui.Gradient.linear(
            from,
            to,
            dark
                ? [
                    PaTokens.bgSunken.withValues(alpha: .1),
                    PaTokens.bgSunken.withValues(alpha: .04),
                  ]
                : [
                    Color.lerp(PaTokens.bgSunken, PaTokens.spectralCore,
                        shape == play ? .2 : .1)!,
                    PaTokens.bgSunken,
                  ],
          ),
      );
    }
    if (quiet) {
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, s * .011)
        ..color = (dark ? PaTokens.bgSunken : PaTokens.spectralCore)
            .withValues(alpha: .7);
      canvas
        ..drawPath(crescent, line)
        ..drawPath(play, line)
        ..restore();
      return;
    }
    // Light gathers on the back of the moon and in the hollow of its bite,
    // and hardly anywhere else.
    canvas
      ..save()
      ..clipPath(crescent)
      // A thread of light round all of it carries the shape to both tips.
      ..drawPath(
        crescent,
        Paint()
          ..style = PaintingStyle.stroke
          ..blendMode = BlendMode.plus
          ..strokeWidth = math.max(1.6, s * .014)
          ..color = PaTokens.spectralCore.withValues(alpha: .2),
      );
    _edge(canvas, moon, s, at: math.pi * .93, reach: 1.0, gain: .75, out: 1);
    _edge(canvas, moon, s, at: math.pi * .36, reach: .6, gain: .6, out: 1);
    _edge(canvas, bite, s,
        at: math.pi * .82, reach: .74, gain: 1, out: -1, wide: 1.5);
    canvas.restore();
    // The play sign: a hair of light all round, stronger towards the moon,
    // where it catches one highlight.
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..blendMode = BlendMode.plus;
    for (final (colour, by, alpha) in [
      (PaTokens.spectralOuter, -1.0, .5),
      (PaTokens.spectralInner, 1.0, .45),
      (PaTokens.spectralCore, .0, .8),
    ]) {
      canvas.drawPath(
        play.shift(Offset(by * s * .005, by * s * .003)),
        line
          ..strokeWidth = math.max(1.3, s * .011)
          ..shader = ui.Gradient.linear(
            Offset(s * .6, s * .3),
            Offset(s * .84, s * .5),
            [
              colour.withValues(alpha: alpha),
              colour.withValues(alpha: alpha * .4),
              colour.withValues(alpha: alpha * .85),
            ],
            const [0, .5, 1],
          ),
      );
    }
    final gleam = play.getBounds();
    canvas
      ..save()
      ..clipPath(play)
      ..drawPath(
        play,
        Paint()
          ..style = PaintingStyle.stroke
          ..blendMode = BlendMode.plus
          ..strokeWidth = s * .05
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * .012)
          ..shader = ui.Gradient.radial(
            Offset(gleam.left, gleam.top + gleam.height * .22),
            s * .12,
            [
              PaTokens.spectralCore.withValues(alpha: .8),
              PaTokens.spectralOuter.withValues(alpha: .35),
              PaTokens.spectralOuter.withValues(alpha: 0),
            ],
            const [0, .45, 1],
          ),
      )
      ..restore();
    canvas.restore();
  }

  /// An arc of light along [circle] round the angle [at]: a white core with
  /// the cold and the warm side a little apart, thinning out to its ends.
  void _edge(
    Canvas canvas,
    Rect circle,
    double s, {
    required double at,
    required double reach,
    required double gain,
    required double out,
    double wide = 1,
  }) {
    final w = s * .013 * wide;
    void line(Color colour, double alpha, double shift, double width,
        [double blur = 0]) {
      final r = circle.inflate(-shift * out);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..blendMode = BlendMode.plus
        ..shader = ui.Gradient.sweep(
          circle.center,
          [
            colour.withValues(alpha: 0),
            colour.withValues(alpha: alpha * gain * .35),
            colour.withValues(alpha: alpha * gain),
            colour.withValues(alpha: alpha * gain * .35),
            colour.withValues(alpha: 0),
          ],
          const [0, .28, .5, .72, 1],
          TileMode.clamp,
          at - reach,
          at + reach,
        );
      if (blur > 0) paint.maskFilter = MaskFilter.blur(BlurStyle.normal, blur);
      canvas.drawArc(r, at - reach, reach * 2, false, paint);
    }

    line(PaTokens.spectralOuter, .3, w * 1.6, w * 3.2, w * 1.6);
    line(PaTokens.spectralOuter, .85, w * .55, w * .9, w * .25);
    line(PaTokens.spectralInner, .8, w * 2.1, w * .9, w * .3);
    line(PaTokens.spectralCore, .95, w * 1.3, w * .9, w * .18);
  }

  /// A triangle with round corners, its centre of weight at [at].
  static Path _play(Offset at, double r) {
    final corners = [
      for (final a in [math.pi, -math.pi / 3, math.pi / 3])
        a == math.pi
            ? at + Offset(r, 0)
            : at + Offset(math.cos(a + math.pi) * r, math.sin(a) * r),
    ];
    final path = Path();
    const round = .24;
    for (var i = 0; i < 3; i++) {
      final a = corners[i], b = corners[(i + 1) % 3], z = corners[(i + 2) % 3];
      final from = Offset.lerp(a, z, round)!, to = Offset.lerp(a, b, round)!;
      i == 0 ? path.moveTo(from.dx, from.dy) : path.lineTo(from.dx, from.dy);
      path.quadraticBezierTo(a.dx, a.dy, to.dx, to.dy);
    }
    return path..close();
  }

  @override
  bool shouldRepaint(_CrescentPainter old) =>
      old.quiet != quiet || old.dark != dark;
}
