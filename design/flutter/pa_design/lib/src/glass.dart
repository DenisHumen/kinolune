// SPDX-License-Identifier: MPL-2.0
//
// Liquid-glass material (DSN-024, docs/design/palette-v2.md «Требование 2»;
// recipe DSN-034): the content beneath blurred and made more saturated, a
// thin veil of the page colour over it, a sheen along the top edge, a 1 px
// rim that is brightest at the top and a soft shadow outside. Every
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

import 'drops.dart';
import 'liquid_glass.dart';
import 'spectral.dart';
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
    this.edge = 1,
    this.child,
  });

  /// Thickness of the material.
  final PaGlassLevel level;

  /// Strength of the spectral edge of the lens; 0: none.
  final double edge;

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

  /// What the glass does to the content beneath it: a Gaussian blur of
  /// [PaGlassTokens.blur], then saturation scaled by
  /// [PaGlassTokens.saturation] (the blur greys colours out; the boost
  /// brings them back, the «vibrant» look). Mirrored edges, so a panel at
  /// the edge of the window does not smear or darken there.
  static ImageFilter backdropFilterOf(PaGlassTokens t) {
    final sigma = sigmaOf(t.blur);
    return ImageFilter.compose(
      outer: ColorFilter.matrix(saturationMatrix(t.saturation)),
      inner: ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.mirror,
      ),
    );
  }

  /// A picture blurred into light ([radius] in logical px), a little more
  /// saturated: blur greys colours out.
  static ImageFilter ambientFilter(double radius) => ImageFilter.compose(
        outer: ColorFilter.matrix(saturationMatrix(1.25)),
        inner: ImageFilter.blur(
          sigmaX: sigmaOf(radius),
          sigmaY: sigmaOf(radius),
          tileMode: TileMode.decal,
        ),
      );

  /// Lens of [level] for liquid glass with refraction (DSN-050).
  static PaLiquidOptics opticsOf(PaGlassLevel level) => switch (level) {
        PaGlassLevel.thin => PaLiquidOptics.thin,
        PaGlassLevel.regular => PaLiquidOptics.regular,
        PaGlassLevel.thick => PaLiquidOptics.thick,
      };

  /// The pane [r] is cut from: its radius and how far it goes on past the
  /// straight side. Null for corners a lens cannot have.
  static (double, EdgeInsets)? _paneOf(BorderRadius r) {
    final top = r.topLeft, bottom = r.bottomLeft;
    if (top != r.topRight || bottom != r.bottomRight) return null;
    if (top.x != top.y || bottom.x != bottom.y) return null;
    if (top == bottom) return (top.x, EdgeInsets.zero);
    // Past the bevel (1.2 radii), so none of the far rim shows.
    if (bottom == Radius.zero) {
      return (top.x, EdgeInsets.only(bottom: top.x * 1.5));
    }
    if (top == Radius.zero) {
      return (bottom.x, EdgeInsets.only(top: bottom.x * 1.5));
    }
    return null;
  }

  /// Whether [context] is already on a panel of glass (DSN-053: no glass on
  /// glass). A second lens there has nothing to bend: the engine gives it
  /// the empty layer of the first one, and it comes out as a black hole.
  static bool isOn(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OnGlass>() != null;

  /// The fill of a control that lies on glass: a quiet matte track in the
  /// text colour of the palette.
  static Color matteOf(BuildContext context) => PaGlassSettings.schemeOf(
        context,
      ).regular.highlight.withValues(alpha: .1);

  @override
  Widget build(BuildContext context) {
    final t = PaGlassSettings.schemeOf(context).level(level);
    final opaque =
        (mode ?? PaGlassSettings.modeOf(context)) == PaGlassMode.opaque;
    // Only a pane without content: the lens takes its place at the end of the
    // fade, and content would lose its state (the focus) in the change.
    if (!opaque && mode == null && child == null && PaGlassStill.of(context)) {
      // Nothing behind to bend: the body and the edge of the lens over a
      // dark page, so the lens that takes its place does not jump out.
      return DecoratedBox(
        decoration: BoxDecoration(
          color: t.tint,
          borderRadius: borderRadius,
        ),
        child: PaSpectralEdge(
          radius: borderRadius.topLeft.x,
          light: PaEdgeLight.quiet,
          child: const SizedBox.expand(),
        ),
      );
    }
    if (!opaque && mode == null && isOn(context)) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: matteOf(context),
          borderRadius: borderRadius,
        ),
        child: Padding(padding: padding, child: child),
      );
    }
    final inside = _OnGlass(
      child: Padding(padding: padding, child: child),
    );

    // Liquid glass (DSN-050): the backdrop seen through a lens that
    // magnifies the middle, bends the rim and catches the light on it,
    // with a little of the frost and the veil of the tokens. One corner
    // radius for the lens: a panel with a straight side (a sheet at the
    // bottom of the window) is a part of a larger pane; other mixed corners
    // keep the recipe below.
    final pane = opaque ? null : _paneOf(borderRadius);
    if (pane != null && PaLiquidGlass.available) {
      final (radius, bleed) = pane;
      final optics = opticsOf(level).over(t.tint).lit(edge);
      return CustomPaint(
        painter: _OutsideShadowPainter(t.shadow, borderRadius),
        child: PaLiquidBackdrop(
          radius: radius,
          bleed: bleed,
          optics: optics,
          blurSigma: sigmaOf(t.blur) * optics.frost,
          saturation: t.saturation,
          tint: t.tint,
          // Menus, sheets and notices are text over whatever is there: as
          // solid as without blur until there is one (UI-076). Thin glass
          // (chips, round buttons) has the veil of the bar: its own tint is
          // a breath of white, and nothing holds a bright picture back yet.
          plain: level == PaGlassLevel.thin
              ? PaGlassDrops.plainOf(context)
              : t.fallback,
          child: inside,
        ),
      );
    }

    // DSN-034 recipe, back to front: soft shadow outside; the blurred,
    // saturated content beneath; a thin veil of the page colour (no warm
    // surface tint, so the content keeps its own colours); a sheen along
    // the top edge; a 1 px rim that is brightest at the top, fades along
    // the sides and catches a little light again at the bottom.
    Widget panel = CustomPaint(
      painter: _GlassPainter(
        fill: opaque ? t.fallback : t.tint,
        // A solid panel is one even colour: light on glass, not on it.
        sheen: opaque ? null : t.sheen,
        radius: borderRadius,
      ),
      foregroundPainter: _RimPainter(t.highlight, borderRadius),
      child: inside,
    );

    if (!opaque) {
      panel = ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(filter: backdropFilterOf(t), child: panel),
      );
    }

    return CustomPaint(
      painter: _OutsideShadowPainter(t.shadow, borderRadius),
      child: panel,
    );
  }
}

/// Glass below is drawn without a lens while [still]: inside a layer that
/// fades in the lens is given the empty layer instead of the page, and the
/// panel is black until the fade ends (DSN-053).
class PaGlassStill extends InheritedWidget {
  /// Marks [child].
  const PaGlassStill({super.key, required this.still, required super.child});

  /// The layer is fading.
  final bool still;

  /// Whether glass at [context] has no page behind it now.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaGlassStill>()?.still ??
      false;

  @override
  bool updateShouldNotify(PaGlassStill oldWidget) => oldWidget.still != still;
}

/// Marks what lies on a [PaGlass].
class _OnGlass extends InheritedWidget {
  const _OnGlass({required super.child});

  @override
  bool updateShouldNotify(_OnGlass oldWidget) => false;
}

/// Fill and sheen of the glass (behind the content).
class _GlassPainter extends CustomPainter {
  const _GlassPainter({
    required this.fill,
    required this.sheen,
    required this.radius,
  });

  final Color fill;
  final Color? sheen;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = radius.toRRect(rect);
    canvas.drawRRect(rrect, Paint()..color = fill);
    final sheen = this.sheen;
    if (sheen == null) return;
    // Sheen: light along the top edge, eased out by ~45 % of the height.
    canvas.drawRRect(
      rrect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            sheen,
            sheen.withValues(alpha: sheen.a * 0.35),
            sheen.withAlpha(0),
          ],
          stops: const <double>[0, 0.18, 0.45],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_GlassPainter old) =>
      old.fill != fill || old.sheen != sheen || old.radius != radius;
}

/// The 1 px rim on top of the content: full [color] along the top edge,
/// a quarter of it on the sides, half again at the bottom, like light
/// caught by the edge of a pane.
class _RimPainter extends CustomPainter {
  const _RimPainter(this.color, this.radius);

  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final a = color.a;
    canvas.drawRRect(
      radius.toRRect(rect.deflate(0.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            color,
            color.withValues(alpha: a * 0.25),
            color.withValues(alpha: a * 0.25),
            color.withValues(alpha: a * 0.5),
          ],
          stops: const <double>[0, 0.3, 0.75, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_RimPainter old) =>
      old.color != color || old.radius != radius;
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
