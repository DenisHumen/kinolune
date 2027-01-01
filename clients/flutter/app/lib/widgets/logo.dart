// SPDX-License-Identifier: MPL-2.0
//
// Kinolune mark and wordmark (logo v3 glass moon, DSN-058, design/brand/v3).
// assets/brand/ holds copies of design/brand/export/{logo,app}
// (`npm run brand:apply` in design/), wordmark.svg of design/brand/src.
// Black glass needs room: below [_glassFrom] the mark is the silver drawing,
// as the app icon does at the same sizes. On light themes it is dark glass.

import 'dart:ui' show ImageFilter;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaLiquidGlass;

import '../branding.dart';
import '../theme/kinolune_theme.dart';

const _glassFrom = 40.0;
const _wordmarkAsset = 'assets/brand/wordmark.svg';

/// Mark (crescent + play) followed by the wordmark, height [size].
class KinoluneLogo extends StatelessWidget {
  const KinoluneLogo({
    super.key,
    this.size = 32,
    this.showName = true,
    this.onPicture = false,
  });

  /// It floats over the picture of the page, not on glass (DSN-054): the
  /// letters stand on a soft dark of their own shape. Over a white sky that
  /// makes them readable, over a dark picture nothing of it is seen.
  final bool onPicture;

  final double size;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    // With the name the row below is one node «Kinolune», not two unnamed
    // images (QA-009).
    final label = showName ? null : kAppName;
    final mark = size >= _glassFrom
        ? Image.asset(
            light ? 'assets/brand/glass-light.png' : 'assets/brand/glass.png',
            width: size,
            height: size,
            filterQuality: FilterQuality.medium,
            semanticLabel: label,
            excludeFromSemantics: showName,
          )
        : SvgPicture.asset(
            light ? 'assets/brand/mark-on-light.svg' : 'assets/brand/mark.svg',
            width: size,
            height: size,
            semanticsLabel: label,
            excludeFromSemantics: showName,
          );
    if (!showName) return mark;
    Widget row({ColorFilter? tint}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tint == null)
          mark
        else
          SvgPicture.asset(
            'assets/brand/mark.svg',
            width: size,
            height: size,
            colorFilter: tint,
            excludeFromSemantics: true,
          ),
        // The silver drawing fills its box more than the glass with its glow.
        SizedBox(width: size * (size >= _glassFrom ? .28 : .34)),
        // Wordmark viewBox is 764x150; cap height ≈ 0.97 of the box.
        SvgPicture.asset(
          _wordmarkAsset,
          height: size * .62,
          colorFilter: tint,
          excludeFromSemantics: true,
        ),
      ],
    );
    Widget shade(double blur, double alpha) => ExcludeSemantics(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: row(
          tint: ColorFilter.mode(
            KColors.sunken.withValues(alpha: alpha),
            BlendMode.srcIn,
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      label: kAppName,
      image: true,
      child: !onPicture
          ? row()
          : RepaintBoundary(
              child: ValueListenableBuilder<double>(
                // UI-076: two blurs of a drawing are a dozen render passes,
                // each slow while the engine still builds its shaders. The
                // shade comes with the lens of the glass.
                valueListenable: PaLiquidGlass.strength,
                builder: (context, k, row) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (k > 0) ...[shade(9, k), shade(2, .7 * k)],
                    row!,
                  ],
                ),
                child: row(),
              ),
            ),
    );
  }
}

/// The flat mark (design/brand/v3/mark.svg) in one colour: the watermark of
/// a picture that is missing (DSN-060). Drawn, not loaded: a grid of cards
/// has it in its first frame.
class FlatMark extends StatelessWidget {
  const FlatMark({super.key, required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _FlatMarkPainter(color));
}

class _FlatMarkPainter extends CustomPainter {
  const _FlatMarkPainter(this.color);

  final Color color;

  /// Both paths of mark.svg, in its box of 1024.
  static final Path _mark = _build();

  static Path _build() {
    final path = Path()..fillType = PathFillType.evenOdd;
    void arc(
      double r,
      double x,
      double y, {
      bool large = false,
      bool cw = true,
    }) => path.arcToPoint(
      Offset(x, y),
      radius: Radius.circular(r),
      largeArc: large,
      clockwise: cw,
    );
    path.moveTo(502.25, 55.46);
    arc(457.14, 944.16, 696.08, large: true, cw: false);
    arc(10.06, 929.53, 683.56, cw: false);
    arc(370.74, 508.76, 73.58);
    arc(10.06, 502.25, 55.46, cw: false);
    path
      ..close()
      ..moveTo(769.43, 769.06);
    arc(366.63, 371.97, 192.87);
    arc(391.31, 769.43, 769.06, cw: false);
    path
      ..close()
      ..moveTo(875.53, 406.9);
    arc(68.57, 875.53, 525.67);
    path.lineTo(669.66, 644.53);
    arc(68.57, 566.81, 585.14);
    path.lineTo(566.81, 347.43);
    arc(68.57, 669.66, 288.04);
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 1024, size.height / 1024)
      ..drawPath(_mark, Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_FlatMarkPainter old) => old.color != color;
}
