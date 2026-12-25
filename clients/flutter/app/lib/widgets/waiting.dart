// SPDX-License-Identifier: MPL-2.0
//
// The shapes of titles that are being read (DSN-054); they come and breathe
// with [PaWaiting].

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'cards.dart' show cardCaptionHeight;

/// A place something will stand in.
class WaitingShape extends StatelessWidget {
  const WaitingShape({super.key, this.width, this.height, this.radius});

  final double? width;
  final double? height;
  final double? radius;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(
        radius ?? KDensity.of(context).cardRadius,
      ),
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [KColors.overlay(.12), KColors.overlay(.05)],
      ),
    ),
  );
}

/// The rows of posters a search will bring.
class WaitingRows extends StatelessWidget {
  const WaitingRows({super.key, this.rows = 2});

  final int rows;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final caption = cardCaptionHeight(d, MediaQuery.textScalerOf(context));
    return PaWaiting(
      label: context.l10n.searchWaiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var r = 0; r < rows; r++) ...[
            Padding(
              padding: EdgeInsets.fromLTRB(d.pageInsets.left, 6, 0, 16),
              child: const WaitingShape(width: 132, height: 18, radius: 6),
            ),
            SizedBox(
              height: d.posterWidth * 1.5 + caption,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.only(left: d.pageInsets.left),
                itemCount: 12,
                separatorBuilder: (_, _) => SizedBox(width: d.gap),
                itemBuilder: (_, _) => Align(
                  alignment: Alignment.topCenter,
                  child: WaitingShape(
                    width: d.posterWidth,
                    height: d.posterWidth * 1.5,
                  ),
                ),
              ),
            ),
            SizedBox(height: d.rowGap),
          ],
        ],
      ),
    );
  }
}
