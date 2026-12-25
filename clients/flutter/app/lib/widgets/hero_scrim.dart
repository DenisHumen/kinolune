// SPDX-License-Identifier: MPL-2.0
//
// The shade under the words of a hero (DSN-053). The picture is the lamp of
// the page, so only the place where the words stand goes dark: a pool of
// shade in the corner under them, eased on every side, never a band across
// the picture. It is as strong as the picture is bright or busy there
// ([HeroGlare]): over a white one the words keep 4.5:1, a dark one stays
// almost as it is. The bar at the top is glass and holds its own words; the
// logo beside it stands on the start side, which steps back as a whole.
// The words over it are [KColors.textPrimary] and [textOnHero].

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaArtGlare, PaMotion;

import '../shell/shell_bleed.dart';
import '../theme/kinolune_theme.dart';

/// A few lines of text over the shaded corner of a hero: brighter than
/// [KColors.textSecondary], so the shade can be lighter.
Color get textOnHero =>
    Color.lerp(KColors.textSecondary, KColors.textPrimary, .72)!;

/// How bright the picture under the words is ([PaArtGlare]); without one the
/// shade is at its strongest.
class HeroGlare extends InheritedWidget {
  const HeroGlare({super.key, required this.glare, required super.child});

  final PaArtGlare glare;

  static PaArtGlare of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeroGlare>()?.glare ??
      PaArtGlare.unknown;

  @override
  bool updateShouldNotify(HeroGlare old) => old.glare != glare;
}

class HeroScrim extends StatelessWidget {
  const HeroScrim({super.key, required this.words, this.high = false});

  /// The words stand over the middle of the picture, not at its foot (a show
  /// with its episodes under them, DSN-054): the pool of shade goes up with
  /// them.
  final bool high;

  /// How far from the start edge of the page the words reach, logical px:
  /// up to there they keep 4.5:1 over a white picture, beyond the picture is
  /// clear. A phone held upright has them all across.
  final double words;

  /// Never less: the title wants some shade on any picture.
  static const _least = .42;

  /// How much of the full shade a picture of brightness [v] needs, so that
  /// [textOnHero] keeps 4.5:1 on its brightest place (a cell is a mean: some
  /// of it is brighter).
  ///
  /// [detail] (0..1) counts too: large eyes, teeth, letters behind a title
  /// make it hard to read from a sofa at any contrast.
  static double strengthFor(double v, [double detail = 0]) {
    const page = .035, allowed = .385, full = .37;
    final busy =
        _least + (1 - _least) * ((detail - .05) / .035).clamp(0.0, 1.0);
    final bright = v * 1.18;
    if (bright <= allowed) return math.min(busy, .7);
    final through = (allowed - page) / (bright - page);
    return ((1 - through) / (1 - full)).clamp(busy, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final glare = HeroGlare.of(context);
    final phone = KDensity.of(context).isPhone;
    return TweenAnimationBuilder<double>(
      tween: Tween(
        end: phone
            ? strengthFor(glare.all)
            : strengthFor(glare.start, glare.detail),
      ),
      duration: PaMotion.of(context).crossfadeArt.duration,
      builder: (context, strength, _) => _shades(context, strength),
    );
  }

  Widget _shades(BuildContext context, double strength) {
    final d = KDensity.of(context);
    final screen = MediaQuery.sizeOf(context);
    if (d.isPhone && screen.height > screen.width) {
      final bg = KColors.bgBase;
      // The words stand across the lower half of the picture: one long ramp
      // down to them. The status bar has a shade of its own.
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              for (final a in const [.0, .02, .1, .26, .5, .72, .84, .88])
                bg.withValues(alpha: a * strength),
            ],
            stops: high
                ? const [0, .08, .17, .26, .36, .47, .64, 1]
                : const [0, .2, .32, .43, .53, .64, .8, 1],
          ),
        ),
      );
    }
    return CustomPaint(
      painter: _CornerShade(
        colour: KColors.bgBase,
        strength: strength,
        start: ShellBleed.startOf(context),
        words: words,
        high: high,
        rtl: Directionality.of(context) == TextDirection.rtl,
        // The logo stands on the picture itself.
        logo: d.isTv || d.isDesktop,
      ),
    );
  }
}

/// The start side of the picture steps back a little from top to bottom, and
/// under the words lies a pool of shade in the shape of an ellipse. Both only
/// thin out towards the end side and the top: nothing between them is brighter
/// than what is around it, so no light seems to come from there.
class _CornerShade extends CustomPainter {
  const _CornerShade({
    required this.colour,
    required this.strength,
    required this.start,
    required this.words,
    required this.high,
    required this.rtl,
    required this.logo,
  });

  final Color colour;
  final double strength;
  final double start;
  final double words;
  final bool high;
  final bool rtl;
  final bool logo;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    if (rtl) {
      canvas
        ..translate(size.width, 0)
        ..scale(-1, 1);
    }
    final h = size.height;
    final side = Rect.fromLTWH(0, 0, start + words * 1.25, h);
    final column = (logo ? .46 : .3) * strength;
    canvas.drawRect(
      side,
      Paint()
        ..shader = LinearGradient(
          colors: [
            for (var i = 0; i <= _steps; i++)
              colour.withValues(alpha: column * _ease(1 - i / _steps)),
          ],
        ).createShader(side),
    );
    // Even under all the words, gone at about twice their width.
    _pool(
      canvas,
      // Its foot is as dark either way: the even part reaches down to it.
      Offset(start + words * .3, high ? h * .66 : h),
      Size(words * 1.62, h * 1.02),
      .7 * strength,
      flat: .46,
    );
    canvas.restore();
  }

  static const _steps = 12;

  void _pool(
    Canvas canvas,
    Offset at,
    Size reach,
    double alpha, {
    required double flat,
  }) {
    final shader = RadialGradient(
      colors: [
        colour.withValues(alpha: alpha),
        for (var i = 0; i <= _steps; i++)
          colour.withValues(alpha: alpha * _ease(1 - i / _steps)),
      ],
      stops: [
        0,
        for (var i = 0; i <= _steps; i++) flat + (1 - flat) * i / _steps,
      ],
    ).createShader(const Rect.fromLTRB(-1, -1, 1, 1));
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(reach.width, reach.height)
      ..drawCircle(Offset.zero, 1, Paint()..shader = shader)
      ..restore();
  }

  /// Without a corner at either end: no line where the shade begins.
  static double _ease(double t) => t * t * t * (t * (t * 6 - 15) + 10);

  @override
  bool shouldRepaint(_CornerShade old) =>
      old.colour != colour ||
      old.strength != strength ||
      old.start != start ||
      old.words != words ||
      old.high != high ||
      old.rtl != rtl ||
      old.logo != logo;
}
