// SPDX-License-Identifier: MPL-2.0
//
// Kinolune mark and wordmark (logo v2 glass crescent, DSN-027, design/brand).
// assets/brand/mark.svg is a copy of design/brand/export/logo/mark.svg
// (`npm run brand:apply` in design/), wordmark.svg of design/brand/src/wordmark.svg.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../branding.dart';

const _markAsset = 'assets/brand/mark.svg';
const _wordmarkAsset = 'assets/brand/wordmark.svg';

/// Mark (crescent + play) followed by the wordmark, height [size].
class KinoluneLogo extends StatelessWidget {
  const KinoluneLogo({super.key, this.size = 32, this.showName = true});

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
    return Semantics(
      container: true,
      label: kAppName,
      image: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          mark,
          SizedBox(width: size * .28),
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
