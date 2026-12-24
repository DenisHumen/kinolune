// SPDX-License-Identifier: MPL-2.0
//
// Kinolune mark and wordmark (logo v3 glass moon, DSN-058, design/brand/v3).
// assets/brand/ holds copies of design/brand/export/{logo,app}
// (`npm run brand:apply` in design/), wordmark.svg of design/brand/src.
// Black glass needs room: below [_glassFrom] the mark is the silver drawing,
// as the app icon does at the same sizes. On light themes it is dark glass.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../branding.dart';

const _glassFrom = 40.0;
const _wordmarkAsset = 'assets/brand/wordmark.svg';

/// Mark (crescent + play) followed by the wordmark, height [size].
class KinoluneLogo extends StatelessWidget {
  const KinoluneLogo({super.key, this.size = 32, this.showName = true});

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
    return Semantics(
      container: true,
      label: kAppName,
      image: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          mark,
          // The silver drawing fills its box more than the glass with its glow.
          SizedBox(width: size * (size >= _glassFrom ? .28 : .34)),
          // Wordmark viewBox is 764x150; cap height ≈ 0.97 of the box.
          SvgPicture.asset(
            _wordmarkAsset,
            height: size * .62,
            excludeFromSemantics: true,
          ),
        ],
      ),
    );
  }
}
