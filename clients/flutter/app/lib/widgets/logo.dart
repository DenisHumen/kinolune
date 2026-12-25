// SPDX-License-Identifier: MPL-2.0
//
// Kinolune mark and wordmark (logo v2 glass crescent, DSN-027, design/brand).
// assets/brand/mark.svg is a copy of design/brand/export/logo/mark.svg
// (`npm run brand:apply` in design/), wordmark.svg of design/brand/src/wordmark.svg.

import 'dart:ui' show ImageFilter;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../theme/kinolune_theme.dart';

const _markAsset = 'assets/brand/mark.svg';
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
    final mark = SvgPicture.asset(
      _markAsset,
      width: size,
      height: size,
      semanticsLabel: showName ? null : kAppName,
      // With the name the row below is one node «Kinolune», not two
      // unnamed images (QA-009).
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
            _markAsset,
            width: size,
            height: size,
            colorFilter: tint,
            excludeFromSemantics: true,
          ),
        SizedBox(width: size * .28),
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
              child: Stack(
                clipBehavior: Clip.none,
                children: [shade(9, 1), shade(2, .7), row()],
              ),
            ),
    );
  }
}
