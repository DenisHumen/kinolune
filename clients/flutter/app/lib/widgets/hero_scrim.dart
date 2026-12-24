// SPDX-License-Identifier: MPL-2.0
//
// The shade under the words of a hero (DSN-053). The picture is the lamp of
// the page, so it stays as bright as it is: only the corner with the words
// goes dark, along the text and up from the bottom, and nothing has an edge.
// The words over it are [KColors.textPrimary] and [textOnHero].

import 'package:material_ui/material_ui.dart';

import '../shell/shell_bleed.dart';
import '../theme/kinolune_theme.dart';

/// A few lines of text over the shaded corner of a hero: brighter than
/// [KColors.textSecondary], so the shade can be lighter.
Color get textOnHero =>
    Color.lerp(KColors.textSecondary, KColors.textPrimary, .72)!;

class HeroScrim extends StatelessWidget {
  const HeroScrim({super.key, required this.words});

  /// How far from the start edge of the page the words reach, logical px:
  /// up to there they keep 4.5:1 over a white picture, beyond the picture is
  /// clear. A phone held upright has them all across.
  final double words;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final bg = KColors.bgBase;
    Color shade(double a) => bg.withValues(alpha: a);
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
              for (final a in const [.3, .06, .04, .24, .62, .8, .88]) shade(a),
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
                    for (final a in const [.6, .58, .5, .34, .15, .04, 0.0])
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
                    for (final a in const [
                      .6, .5, .28, .1, .02, 0.0, .2, .42, .56, .62, //
                    ])
                      shade(a),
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
