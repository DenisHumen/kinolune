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
  const HeroScrim({super.key});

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
        double at(double share) => total.isFinite && total > bleed
            ? (bleed + (total - bleed) * share) / total
            : share;
        return Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: [
                    // Under the glass of the sidebar, which darkens too.
                    shade(bleed > 0 ? .5 : .74),
                    shade(.74),
                    shade(.64),
                    shade(.34),
                    shade(.1),
                    shade(0),
                  ],
                  stops: [0, at(0), at(.2), at(.44), at(.6), at(.76)],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    // The navigation stands on the picture.
                    for (final a in const [.6, .5, .28, .1, .02, 0.0, .3])
                      shade(a),
                  ],
                  stops: const [0, .06, .14, .22, .3, .55, 1],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
