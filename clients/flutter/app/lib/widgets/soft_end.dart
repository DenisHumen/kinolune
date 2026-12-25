// SPDX-License-Identifier: MPL-2.0
//
// A list that goes on under the end of its place goes out softly there, not
// with a cut (DSN-054). The list keeps [height] free after its last row.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

class SoftEnd extends StatelessWidget {
  const SoftEnd({
    super.key,
    this.on = true,
    this.height = 28,
    required this.child,
  });

  final bool on;
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) => !on
      ? child
      : ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [KColors.onArt.withValues(alpha: 0), KColors.onArt],
            stops: [0, r.height <= 0 ? 1 : (height / r.height).clamp(0.0, 1.0)],
          ).createShader(r),
          child: child,
        );
}
