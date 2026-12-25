// SPDX-License-Identifier: MPL-2.0
//
// UI-073, DSN-053: a panel of page content (a group of settings, the
// technical details, a source): a matte surface, as grouped lists are on
// Apple platforms. The light of the room falls through it and catches its
// upper edge. No blur: glass belongs to what floats over the content, the
// navigation, menus, sheets, the player. Without the light («Reduce
// transparency», high contrast) it is the flat raised surface.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import '../theme/kinolune_theme.dart';

class KPanel extends StatelessWidget {
  const KPanel({
    super.key,
    required this.borderRadius,
    required this.child,
    this.padding,
  });

  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Widget child;

  /// The matte over the lit page: a little lighter than the page, and it
  /// holds a part of the light back, so its small text keeps 4.5:1 without
  /// the page around it going dark ([roomCeiling]).
  static Color get matte => Color.alphaBlend(
    KColors.overlay(.06),
    KColors.bgBase.withValues(alpha: .4),
  );

  @override
  Widget build(BuildContext context) {
    final lit = PaAmbientLight.modeOf(context) != PaAmbientMode.off;
    return CustomPaint(
      foregroundPainter: lit ? _EdgePainter(borderRadius) : null,
      child: ClipRRect(
        borderRadius: borderRadius,
        child: ColoredBox(
          color: lit ? matte : KColors.bgElevated,
          child: padding == null
              ? child
              : Padding(padding: padding!, child: child),
        ),
      ),
    );
  }
}

/// A hairline of light along the top, gone half way down.
class _EdgePainter extends CustomPainter {
  const _EdgePainter(this.radius);

  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // The same short edge on a tall panel and on a low one.
    final reach = size.height <= 0 ? 1.0 : (90 / size.height).clamp(.05, 1.0);
    canvas.drawRRect(
      radius.toRRect(rect.deflate(.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [KColors.overlay(.16), KColors.overlay(.03)],
          stops: [0, reach],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_EdgePainter old) => old.radius != radius;
}
