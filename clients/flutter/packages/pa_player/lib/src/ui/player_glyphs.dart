// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The transport signs of the player bar (DSN-047), drawn as one family:
/// the same stroke, the same round corners, the same optical weight at every
/// size. Icon fonts mix weights, and the skip arrows have no sign for every
/// step of the settings.
enum PlayerGlyph { play, pause, previous, next, back, forward, expand, shrink }

/// Draws a [PlayerGlyph] into a square of [size]; [label] is the number of
/// seconds inside the skip arrows.
class PlayerGlyphIcon extends StatelessWidget {
  const PlayerGlyphIcon(
    this.glyph, {
    super.key,
    required this.color,
    required this.size,
    this.label,
  });

  final PlayerGlyph glyph;
  final Color color;
  final double size;
  final String? label;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: _GlyphPainter(glyph, color),
      child: label == null
          ? null
          : Center(
              child: Padding(
                // The arrow head is above the middle of the circle.
                padding: EdgeInsets.only(top: size * .1),
                child: Text(
                  label!,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: color,
                    fontSize: size * .34,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.4,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
    ),
  );
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color);

  final PlayerGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Everything below is on a 24 × 24 grid.
    canvas.scale(size.width / 24);
    final fill = Paint()..color = color;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    switch (glyph) {
      case PlayerGlyph.play:
        // A little to the right: the weight of a triangle is at its base.
        _triangle(canvas, const Offset(6.6, 4.2), 13.6, 15.6);
      case PlayerGlyph.pause:
        for (final x in const [5.6, 13.8]) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, 4.4, 4.6, 15.2),
              const Radius.circular(1.7),
            ),
            fill,
          );
        }
      case PlayerGlyph.next:
        _triangle(canvas, const Offset(5, 6.2), 10, 11.6);
        _bar(canvas, 16.4, fill);
      case PlayerGlyph.previous:
        canvas
          ..translate(24, 0)
          ..scale(-1, 1);
        _triangle(canvas, const Offset(5, 6.2), 10, 11.6);
        _bar(canvas, 16.4, fill);
      case PlayerGlyph.forward:
        _turn(canvas, line, fill);
      case PlayerGlyph.back:
        canvas
          ..translate(24, 0)
          ..scale(-1, 1);
        _turn(canvas, line, fill);
      case PlayerGlyph.expand:
        _corners(canvas, line, 4.6, 4.2);
      case PlayerGlyph.shrink:
        _corners(canvas, line, 9, -4.4);
    }
  }

  /// A right-pointing triangle with rounded corners.
  void _triangle(Canvas canvas, Offset at, double w, double h) {
    const r = 1.5;
    final path = Path()
      ..moveTo(at.dx + r, at.dy + r)
      ..lineTo(at.dx + w - r, at.dy + h / 2)
      ..lineTo(at.dx + r, at.dy + h - r)
      ..close();
    canvas
      ..drawPath(path, Paint()..color = color)
      ..drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * 2
          ..strokeJoin = StrokeJoin.round,
      );
  }

  void _bar(Canvas canvas, double x, Paint fill) => canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(x, 6.2, 2.8, 11.6),
      const Radius.circular(1.3),
    ),
    fill,
  );

  /// Most of a circle that ends in an arrow head at the top, clockwise.
  void _turn(Canvas canvas, Paint line, Paint fill) {
    const centre = Offset(12, 13), radius = 8.4;
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius),
      -math.pi / 2 + .42,
      math.pi * 2 - .84,
      false,
      line,
    );
    final tip = Path()
      ..moveTo(12.1, 1.9)
      ..lineTo(16.3, 4.9)
      ..lineTo(12.1, 7.9)
      ..close();
    canvas
      ..drawPath(tip, fill)
      ..drawPath(tip, line..strokeWidth = 1.1);
  }

  /// Four corners, [inset] from the edge; [arm] points in or out.
  void _corners(Canvas canvas, Paint line, double inset, double arm) {
    for (final (sx, sy) in const [(1, 1), (-1, 1), (1, -1), (-1, -1)]) {
      canvas
        ..save()
        ..translate(12, 12)
        ..scale(sx.toDouble(), sy.toDouble())
        ..drawPath(
          Path()
            ..moveTo(inset - 12, inset - 12 + arm)
            ..lineTo(inset - 12, inset - 12)
            ..lineTo(inset - 12 + arm, inset - 12),
          line,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph || old.color != color;
}
