// SPDX-License-Identifier: MPL-2.0
//
// Drops of glass (DSN-053): several controls on one surface of liquid glass
// that merge, split and change shape. All of them are one backdrop filter,
// so a bar of three drops costs one blur; where two drops come within
// [PaGlassDrops.blend] of each other a neck grows between them, as between
// two drops of water, and it tears when they part.
//
// Drops of one surface stand on one line (the same vertical centre). The
// outline is worked out here ([PaDrop.outline]) for the clip, the shadow and
// the quiet version without a blur, and once more by the shader for the
// light. Weak devices, «Reduce transparency» and high contrast get the same
// shapes in the opaque colour of the material.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'glass.dart';
import 'liquid_glass.dart';

/// One drop: a rounded box inside a [PaGlassDrops] surface.
@immutable
class PaDrop {
  /// A drop at [rect] with corners of [radius].
  const PaDrop(this.rect, {required this.radius});

  /// A drop with round ends.
  PaDrop.capsule(this.rect) : radius = rect.height / 2;

  /// Place and size inside the surface.
  final Rect rect;

  /// Corner radius.
  final double radius;

  /// Between two drops.
  static PaDrop lerp(PaDrop a, PaDrop b, double t) => PaDrop(
        Rect.lerp(a.rect, b.rect, t)!,
        radius: a.radius + (b.radius - a.radius) * t,
      );

  double _distance(double x, double y) {
    final r = math.min(radius, rect.shortestSide / 2);
    final qx = (x - rect.center.dx).abs() - rect.width / 2 + r;
    final qy = (y - rect.center.dy).abs() - rect.height / 2 + r;
    final ox = math.max(qx, 0.0), oy = math.max(qy, 0.0);
    return math.sqrt(ox * ox + oy * oy) + math.min(math.max(qx, qy), 0.0) - r;
  }

  /// Signed distance of a point to all [drops] joined over [blend] px; the
  /// same sum as in the shader.
  static double distance(List<PaDrop> drops, double blend, Offset p) {
    final k = math.max(blend, .001);
    var d = drops.first._distance(p.dx, p.dy);
    for (final drop in drops.skip(1)) {
      final e = drop._distance(p.dx, p.dy);
      final h = math.max(k - (d - e).abs(), 0.0) / k;
      d = math.min(d, e) - h * h * k * .25;
    }
    return d;
  }

  /// Half the height of this drop at [x]; below 0 where it is not.
  double _half(double x) {
    final r = math.min(radius, rect.shortestSide / 2);
    final q = (x - rect.center.dx).abs() - rect.width / 2 + r;
    if (q > r) return -1;
    return rect.height / 2 - r + (q <= 0 ? r : math.sqrt(r * r - q * q));
  }

  /// The last outlines: the shadow, the clip and the fill of one surface ask
  /// for the same one, and so does the next frame of a bar at rest.
  static final _outlines = <(List<PaDrop>, double, Path)>[];

  /// The outline of [drops] with the necks between them. Not to be changed.
  static Path outline(List<PaDrop> drops, double blend) {
    for (final (d, b, path) in _outlines) {
      if (b == blend && listEquals(d, drops)) return path;
    }
    final path = _outline(drops, blend);
    _outlines.add((List.of(drops), blend, path));
    if (_outlines.length > 6) _outlines.removeAt(0);
    return path;
  }

  /// The drops that are there, from the left.
  static List<PaDrop> _shown(List<PaDrop> drops) => [
        for (final d in drops)
          if (d.rect.width > .5 && d.rect.height > .5) d,
      ]..sort((a, b) => a.rect.left.compareTo(b.rect.left));

  /// Whether a neck grows between two of [shown].
  static bool _joined(List<PaDrop> shown, double blend) {
    if (blend <= .01) return false;
    for (var i = 1; i < shown.length; i++) {
      if (shown[i].rect.left - shown[i - 1].rect.right < blend) return true;
    }
    return false;
  }

  /// This drop on its own.
  RRect get _box => RRect.fromRectAndRadius(
        rect,
        Radius.circular(math.min(radius, rect.height / 2)),
      );

  static Path _outline(List<PaDrop> drops, double blend) {
    final path = Path();
    final shown = _shown(drops);
    if (!_joined(shown, blend)) {
      for (final d in shown) {
        path.addRRect(d._box);
      }
      return path;
    }
    // Column by column: the half height of the glass. The drops share a
    // centre line, so the lower half mirrors the upper one. A drop on its
    // own is known exactly; only a neck is searched for, upwards from the
    // taller of its drops (joining them only ever adds glass).
    final cy = shown.first.rect.center.dy;
    final from = shown.first.rect.left - 1;
    var to = from;
    for (final d in shown) {
      to = math.max(to, d.rect.right + 1);
    }
    var run = <Offset>[];
    void end() {
      if (run.length > 1) {
        path.moveTo(run.first.dx, cy - run.first.dy);
        for (final p in run.skip(1)) {
          path.lineTo(p.dx, cy - p.dy);
        }
        for (final p in run.reversed) {
          path.lineTo(p.dx, cy + p.dy);
        }
        path.close();
      }
      run = <Offset>[];
    }

    var x = from;
    while (x <= to) {
      var lo = -1.0;
      for (final d in shown) {
        lo = math.max(lo, d._half(x));
      }
      // Where the glass is one straight edge the next columns say the same.
      var step = .5;
      if (lo >= 0 && distance(drops, blend, Offset(x, cy - lo)).abs() < .02) {
        for (final d in shown) {
          final r = math.min(d.radius, d.rect.shortestSide / 2);
          if (x < d.rect.left + r || x + 8 > d.rect.right - r) continue;
          if (shown.every(
            (o) =>
                identical(o, d) ||
                o.rect.left > x + 8 + blend * 2 ||
                o.rect.right < x - blend * 2,
          )) step = 8;
        }
      } else if (distance(drops, blend, Offset(x, cy)) <= 0) {
        lo = math.max(lo, 0);
        var hi = lo + blend * .25 + 1;
        // A gap between two drops: the neck may be far lower than they are.
        if (distance(drops, blend, Offset(x, cy - hi)) < 0) {
          hi = cy - shown.map((d) => d.rect.top).reduce(math.min) + blend;
        }
        for (var i = 0; i < 9; i++) {
          final mid = (lo + hi) / 2;
          distance(drops, blend, Offset(x, cy - mid)) > 0 ? hi = mid : lo = mid;
        }
      } else {
        end();
        x += .5;
        continue;
      }
      run.add(Offset(x, lo));
      x += step;
    }
    end();
    return path;
  }

  @override
  bool operator ==(Object other) =>
      other is PaDrop && other.rect == rect && other.radius == radius;

  @override
  int get hashCode => Object.hash(rect, radius);
}

/// A surface of liquid glass in the shape of [drops], under [child]. The
/// child is not clipped to the drops: place the content over them.
class PaGlassDrops extends StatelessWidget {
  /// Glass in the shape of [drops] (four at most).
  const PaGlassDrops({
    super.key,
    required this.drops,
    this.blend = 18,
    this.edge = 1,
    this.presence = 1,
    this.child,
  }) : assert(drops.length <= 4);

  /// The shapes, in the coordinates of this widget's box.
  final List<PaDrop> drops;

  /// Two drops closer than this begin to flow into each other.
  final double blend;

  /// Strength of the spectral edge: below 1 where another element of the
  /// screen is the one to look at (the menu of a TV under the focus).
  final double edge;

  /// 0..1: how much of the material is there while it appears.
  final double presence;

  /// Content over the glass.
  final Widget? child;

  /// The veil of the page colour over the glass: with the shader the bright
  /// content is held back by the optics; the plain blur needs more of it
  /// for the labels (BUG-124).
  static const double veil = .3, plainVeil = .72;

  /// The veil of glass without its lens.
  static Color plainOf(BuildContext context) =>
      PaGlassSettings.schemeOf(context)
          .regular
          .tint
          .withValues(alpha: plainVeil);

  @override
  Widget build(BuildContext context) {
    if (drops.isEmpty) return child ?? const SizedBox.shrink();
    final scheme = PaGlassSettings.schemeOf(context);
    final t = scheme.level(PaGlassLevel.regular);
    final opaque = PaGlassSettings.modeOf(context) == PaGlassMode.opaque;
    final p = presence.clamp(0.0, 1.0);
    final Widget glass;
    if (!opaque && PaLiquidGlass.available) {
      final light = t.tint.computeLuminance() >= .4;
      final optics = PaLiquidOptics.control.over(t.tint).lit(edge);
      glass = PaLiquidBackdrop(
        radius: 0,
        optics: optics,
        blurSigma: PaGlass.sigmaOf(t.blur) * optics.frost * p,
        saturation: 1 + (t.saturation - 1) * p,
        tint: t.tint.withValues(alpha: (light ? plainVeil : veil) * p),
        // Until the lens is there (UI-076) the labels need what they need
        // without the shader.
        plain: t.tint.withValues(alpha: plainVeil * p),
        drops: drops,
        blend: blend,
      );
    } else {
      final paint = CustomPaint(
        painter: _DropsPainter(
          drops: drops,
          blend: blend,
          fill: opaque
              ? t.fallback.withValues(alpha: t.fallback.a * p)
              : t.tint.withValues(alpha: plainVeil * p),
          rim: t.highlight.withValues(alpha: t.highlight.a * p),
        ),
      );
      glass = opaque
          ? paint
          : ClipPath(
              clipper: PaDropsClipper(drops, blend),
              child: BackdropFilter(
                filter: PaGlass.backdropFilterOf(t),
                child: paint,
              ),
            );
    }
    return CustomPaint(
      painter: _DropsShadow(drops, blend, t.shadow, p),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: IgnorePointer(child: glass)),
          if (child != null) Positioned.fill(child: child!),
        ],
      ),
    );
  }
}

/// Clips to the outline of [drops]: for what moves inside the glass, a lens
/// on its way from one drop to another.
class PaDropsClipper extends CustomClipper<Path> {
  /// The outline of [drops] joined over [blend] px.
  const PaDropsClipper(this.drops, this.blend);

  /// The shapes.
  final List<PaDrop> drops;

  /// Reach of the neck, as in [PaGlassDrops.blend].
  final double blend;

  @override
  Path getClip(Size size) => PaDrop.outline(drops, blend);

  @override
  bool shouldReclip(PaDropsClipper old) =>
      old.blend != blend || !listEquals(old.drops, drops);
}

/// The quiet version: an even fill and a hairline, brighter at the top.
class _DropsPainter extends CustomPainter {
  const _DropsPainter({
    required this.drops,
    required this.blend,
    required this.fill,
    required this.rim,
  });
  final List<PaDrop> drops;
  final double blend;
  final Color fill;
  final Color rim;

  @override
  void paint(Canvas canvas, Size size) {
    final path = PaDrop.outline(drops, blend);
    canvas
      ..drawPath(path, Paint()..color = fill)
      ..save()
      ..clipPath(path)
      ..drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              rim,
              rim.withValues(alpha: rim.a * .3),
              rim.withValues(alpha: rim.a * .5),
            ],
          ).createShader(path.getBounds()),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_DropsPainter old) =>
      old.blend != blend ||
      old.fill != fill ||
      old.rim != rim ||
      !listEquals(old.drops, drops);
}

/// A soft shadow outside the drops only.
class _DropsShadow extends CustomPainter {
  _DropsShadow(this.drops, this.blend, this.shadow, this.presence)
      : super(repaint: PaLiquidGlass.strength);
  final List<PaDrop> drops;
  final double blend;
  final BoxShadow shadow;
  final double presence;

  @override
  void paint(Canvas canvas, Size size) {
    final path = PaDrop.outline(drops, blend);
    final reach = shadow.blurRadius * 2 + shadow.offset.distance;
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(path.getBounds().inflate(reach))
          ..addPath(path, Offset.zero),
      );
    final paint = shadow.toPaint()
      ..color = shadow.color.withValues(alpha: shadow.color.a * presence * .7);
    final shown = PaDrop._shown(drops);
    if (PaLiquidGlass.strength.value <= 0 && !PaDrop._joined(shown, blend)) {
      // The engine blurs a rounded box in one go; any other shape takes
      // three more render passes, and each of them waits its turn while the
      // app starts (UI-076). The eye cannot tell them apart.
      for (final d in shown) {
        canvas.drawRRect(d._box.shift(shadow.offset), paint);
      }
    } else {
      canvas.drawPath(path.shift(shadow.offset), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DropsShadow old) =>
      old.presence != presence ||
      old.blend != blend ||
      old.shadow != shadow ||
      !listEquals(old.drops, drops);
}
