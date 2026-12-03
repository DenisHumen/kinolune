// SPDX-License-Identifier: MPL-2.0
//
// Liquid-glass material (DSN-024, docs/design/palette-v2.md «Требование 2»):
// a translucent panel over blurred, slightly saturated content, with a 1 px
// edge highlight, a sheen along the top edge and a soft shadow outside. Every
// value comes from the `glass.<level>.*` tokens (PaGlassScheme, generated);
// in a palette they are derived from the palette roles by the generator.
//
// Without blur — a weak device (performance profile), the app's «Reduce
// transparency» setting or the system one, or high contrast — the panel is
// drawn with the `fallback` colour instead: no BackdropFilter at all, so it
// costs nothing on TV boxes. On Apple platforms a native material can later
// be put behind the same API.

import 'dart:ui' show ImageFilter;

import 'package:flutter/widgets.dart';

import 'tokens.g.dart';

/// Thickness of the glass: `thin` for OSD and chips, `regular` for panels
/// and menus, `thick` for modals.
enum PaGlassLevel { thin, regular, thick }

/// How a [PaGlass] is drawn.
enum PaGlassMode {
  /// Blurred, saturated backdrop under a translucent tint.
  glass,

  /// No blur: the `fallback` colour of the level.
  opaque,
}

/// Performance profile of the device as far as the material is concerned.
enum PaPerformanceProfile {
  /// Backdrop blur is affordable.
  full,

  /// Weak GPU, TV box, power saving: no backdrop blur anywhere.
  reduced,
}

/// Tokens of one [PaGlassLevel].
extension PaGlassSchemeLevel on PaGlassScheme {
  /// The tokens of [level].
  PaGlassTokens level(PaGlassLevel level) => switch (level) {
        PaGlassLevel.thin => thin,
        PaGlassLevel.regular => regular,
        PaGlassLevel.thick => thick,
      };
}

/// Ambient glass settings for the subtree: which scheme or palette the
/// material follows and whether blur is allowed.
///
/// The app puts one above its screens: [scheme] from the active theme or
/// palette, [performance] from the device profile, [reduceTransparency]
/// from its own setting or-ed with the system one (Flutter does not expose
/// the system flag; the platform layer passes it in). High contrast
/// ([MediaQueryData.highContrast]) turns the glass opaque by itself.
class PaGlassSettings extends InheritedWidget {
  /// Settings for [child].
  const PaGlassSettings({
    super.key,
    this.scheme = PaGlassScheme.dark,
    this.performance = PaPerformanceProfile.full,
    this.reduceTransparency = false,
    required super.child,
  });

  /// Glass tokens of the active colour scheme or palette.
  final PaGlassScheme scheme;

  /// Device performance profile; [PaPerformanceProfile.reduced] disables blur.
  final PaPerformanceProfile performance;

  /// «Reduce transparency» (app setting or system accessibility setting).
  final bool reduceTransparency;

  /// The closest settings, or null.
  static PaGlassSettings? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaGlassSettings>();

  /// The scheme in effect: from the closest settings, dark by default.
  static PaGlassScheme schemeOf(BuildContext context) =>
      maybeOf(context)?.scheme ?? PaGlassScheme.dark;

  /// The mode in effect: [PaGlassMode.opaque] when the performance profile
  /// is reduced, transparency is reduced or high contrast is on.
  static PaGlassMode modeOf(BuildContext context) {
    final s = maybeOf(context);
    final opaque = s?.performance == PaPerformanceProfile.reduced ||
        (s?.reduceTransparency ?? false) ||
        (MediaQuery.maybeHighContrastOf(context) ?? false);
    return opaque ? PaGlassMode.opaque : PaGlassMode.glass;
  }

  @override
  bool updateShouldNotify(PaGlassSettings oldWidget) =>
      scheme != oldWidget.scheme ||
      performance != oldWidget.performance ||
      reduceTransparency != oldWidget.reduceTransparency;
}

/// A panel of liquid glass.
///
/// ```dart
/// PaGlass(
///   level: PaGlassLevel.regular,
///   borderRadius: BorderRadius.circular(16),
///   padding: const EdgeInsets.all(16),
///   child: Text('…'),
/// )
/// ```
class PaGlass extends StatelessWidget {
  /// A glass panel around [child].
  const PaGlass({
    super.key,
    this.level = PaGlassLevel.regular,
    this.borderRadius = BorderRadius.zero,
    this.padding = EdgeInsets.zero,
    this.mode,
    this.child,
  });

  /// Thickness of the material.
  final PaGlassLevel level;

  /// Corner radii of the panel (clip, tint, edge and shadow follow them).
  final BorderRadius borderRadius;

  /// Space between the edge and [child].
  final EdgeInsetsGeometry padding;

  /// Forces a mode; null follows [PaGlassSettings.modeOf].
  final PaGlassMode? mode;

  /// Content on the glass.
  final Widget? child;

  /// Skia's conversion of a blur radius in px to a Gaussian sigma.
  static double sigmaOf(double radius) =>
      radius > 0 ? radius * 0.57735 + 0.5 : 0;

  /// Colour matrix that scales saturation by [s] (Rec. 709 luma).
  static List<double> saturationMatrix(double s) {
    const r = 0.2126, g = 0.7152, b = 0.0722;
    final i = 1 - s;
    return <double>[
      r * i + s, g * i, b * i, 0, 0, //
      r * i, g * i + s, b * i, 0, 0, //
      r * i, g * i, b * i + s, 0, 0, //
      0, 0, 0, 1, 0, //
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = PaGlassSettings.schemeOf(context).level(level);
    final opaque =
        (mode ?? PaGlassSettings.modeOf(context)) == PaGlassMode.opaque;

    Widget panel = DecoratedBox(
      decoration: BoxDecoration(
        color: opaque ? t.fallback : t.tint,
        borderRadius: borderRadius,
      ),
      child: DecoratedBox(
        // Sheen: light along the top edge, gone by a third of the height.
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[t.sheen, t.sheen.withAlpha(0)],
            stops: const <double>[0, 0.35],
          ),
        ),
        position: DecorationPosition.background,
        child: DecoratedBox(
          // 1 px edge on top of the content, like the rim of the glass.
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(color: t.highlight),
          ),
          child: Padding(padding: padding, child: child),
        ),
      ),
    );

    if (!opaque) {
      final sigma = sigmaOf(t.blur);
      panel = ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.compose(
            outer: ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
            inner: ColorFilter.matrix(saturationMatrix(t.saturation)),
          ),
          child: panel,
        ),
      );
    }

    return CustomPaint(
      painter: _OutsideShadowPainter(t.shadow, borderRadius),
      child: panel,
    );
  }
}

/// Paints a box shadow only outside the rounded rect, so it does not darken
/// what the glass shows through.
class _OutsideShadowPainter extends CustomPainter {
  const _OutsideShadowPainter(this.shadow, this.radius);

  final BoxShadow shadow;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = radius.toRRect(Offset.zero & size);
    final reach = shadow.blurRadius * 2 +
        shadow.spreadRadius.abs() +
        shadow.offset.distance;
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect((Offset.zero & size).inflate(reach))
      ..addRRect(rrect);
    canvas
      ..save()
      ..clipPath(outside)
      ..drawRRect(
        rrect.shift(shadow.offset).inflate(shadow.spreadRadius),
        shadow.toPaint(),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_OutsideShadowPainter old) =>
      old.shadow != shadow || old.radius != radius;
}
