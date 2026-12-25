// SPDX-License-Identifier: MPL-2.0
//
// What plays somewhere else (DSN-054): on the TV in the next room, on a
// device the film was sent to. One capsule over the tabs for all of them, as
// tall and as round as the mini player: the picture, the name, where it
// plays, and the one button with the ring; the ring is the film, lit as far
// as it was watched.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../theme/kinolune_theme.dart';
import 'artwork.dart';

class ElsewhereBar extends StatelessWidget {
  const ElsewhereBar({
    super.key,
    required this.title,
    required this.where,
    required this.whereIcon,
    required this.artUrl,
    required this.artSeed,
    this.openKey,
    this.onOpen,
    required this.actions,
    this.below,
  });

  final String title;

  /// «Playing on Living room TV».
  final String where;
  final IconData whereIcon;
  final String? artUrl;
  final String artSeed;

  /// The capsule itself opens the controls.
  final Key? openKey;
  final VoidCallback? onOpen;

  /// At the end: play with the ring, then the quieter ones.
  final List<Widget> actions;

  /// A line of time under the row, in a wide window.
  final Widget? below;

  /// Half the height of the capsule.
  static const double radius = 32;

  @override
  Widget build(BuildContext context) {
    final row = SizedBox(
      height: 64,
      child: Row(
        children: [
          const SizedBox(width: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox.square(
              dimension: 44,
              child: artUrl == null
                  ? ColoredBox(
                      color: KColors.overlay(.1),
                      child: Icon(
                        whereIcon,
                        size: 22,
                        color: KColors.textPrimary,
                      ),
                    )
                  : Artwork(url: artUrl, seed: artSeed, style: ArtStyle.album),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: _words(context)),
          const SizedBox(width: 6),
          ...actions,
          const SizedBox(width: 8),
        ],
      ),
    );
    return PaGlass(
      borderRadius: BorderRadius.circular(radius),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: openKey,
          onTap: onOpen,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              row,
              if (below case final line?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: line,
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// The capsule keeps its height: its lines grow up to 1.3x, the full size
  /// is on the page behind it.
  Widget _words(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.titleSmall?.copyWith(
              fontSize: 15,
              height: 1.25,
              fontWeight: FontWeight.w600,
              letterSpacing: -.2,
            ),
          ),
          Text(
            where,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.bodySmall?.copyWith(
              fontSize: 13,
              height: 1.25,
              color: KColors.textPrimary.withValues(alpha: .76),
            ),
          ),
        ],
      ),
    );
  }
}
