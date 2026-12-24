// SPDX-License-Identifier: MPL-2.0
//
// The shade under the words of a hero (DSN-053). It is as strong as the
// picture is bright ([HeroGlare]): over a white one the words keep 4.5:1, a
// dark one stays almost as it is. The picture is the lamp of
// the page, so it stays as bright as it is: only the corner with the words
// goes dark, along the text and up from the bottom, and nothing has an edge.
// The words over it are [KColors.textPrimary] and [textOnHero].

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
  const HeroScrim({super.key, required this.words});

  /// How far from the start edge of the page the words reach, logical px:
  /// up to there they keep 4.5:1 over a white picture, beyond the picture is
  /// clear. A phone held upright has them all across.
  final double words;

  /// Never less: the navigation and the title want some shade on any picture.
  static const _least = .42;

  /// How much of the full shade a picture of brightness [v] needs, so that
  /// [textOnHero] keeps 4.5:1 on its brightest place (a cell is a mean: some
  /// of it is brighter).
  static double strengthFor(double v) {
    const page = .035, allowed = .385, full = .37;
    final bright = v * 1.18;
    if (bright <= allowed) return _least;
    final through = (allowed - page) / (bright - page);
    return ((1 - through) / (1 - full)).clamp(_least, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final glare = HeroGlare.of(context);
    final phone = KDensity.of(context).isPhone;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: strengthFor(phone ? glare.all : glare.start)),
      duration: PaMotion.of(context).crossfadeArt.duration,
      builder: (context, strength, _) => _shades(context, strength),
    );
  }

  Widget _shades(BuildContext context, double strength) {
    final d = KDensity.of(context);
    final bg = KColors.bgBase;
    Color shade(double a) => bg.withValues(alpha: a * strength);
    // The bar and the clock at the top have their shade on any picture.
    Color top(double a) => bg.withValues(alpha: a * (.4 + .6 * strength));
    final screen = MediaQuery.sizeOf(context);
    if (d.isPhone && screen.height > screen.width) {
      // The words stand across the lower half of the picture.
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            // The status bar and the buttons stand on the top of it.
            colors: [
              top(.3),
              top(.06),
              for (final a in const [.04, .24, .62, .8, .88]) shade(a),
            ],
            stops: const [0, .14, .34, .46, .6, .8, 1],
          ),
        ),
      );
    }
    final bleed = ShellBleed.startOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final total = c.maxWidth;
        double at(double share) => total.isFinite && total > 0
            ? ((bleed + words * share) / total).clamp(0.0, 1.0)
            : (share / 2).clamp(0.0, 1.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: [
                    for (final a in const [.46, .44, .4, .26, .1, .03, 0.0])
                      shade(a),
                  ],
                  stops: [
                    0,
                    for (final x in const [.6, 1.0, 1.25, 1.5, 1.7, 1.9]) at(x),
                  ],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    // The navigation stands on the top of the picture, the
                    // words on its lower half.
                    for (final a in const [.6, .5, .28, .1, .02]) top(a),
                    for (final a in const [0.0, .3, .5, .6, .64]) shade(a),
                  ],
                  stops: const [0, .06, .14, .22, .3, .4, .52, .62, .76, 1],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
