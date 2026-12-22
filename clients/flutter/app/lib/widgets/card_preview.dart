// SPDX-License-Identifier: MPL-2.0
//
// The glass preview of a card (redesign v2, DSN-030; palette-v2 «Всплывающее
// окошко при наведении»): when the pointer or the remote's focus rests on a
// poster or a still for 3 s, a small panel beside it says what the title is
// — name, year · genre · runtime · rating, two or three lines of the
// overview, the watched part — with «Смотреть» and «Подробнее», and above
// them a strip of stills (DSN-037, preview_stills.dart). PaCardHover
// (pa_design) opens it on glass; this file is only its content.

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/title_facts.dart';
import '../theme/kinolune_theme.dart';
import 'preview_stills.dart';

/// Content of the preview popup of [item].
class KItemPreview extends StatelessWidget {
  const KItemPreview({
    super.key,
    required this.item,
    this.onPlay,
    this.onDetails,
    this.progress,
    this.subtitle,
    this.backdropShown = false,
    this.overviewLines = 3,
  });

  final LibraryItem item;

  /// «Смотреть»; null hides the button.
  final VoidCallback? onPlay;

  /// «Подробнее»; null hides the button.
  final VoidCallback? onDetails;

  /// Watched part 0…1, null hides the bar.
  final double? progress;

  /// A line under the title instead of the item's own (an episode's show).
  final String? subtitle;

  /// The page shows the item's backdrop above (the TV plaque): the stills
  /// leave it out.
  final bool backdropShown;

  /// Lines of the overview at most.
  final int overviewLines;

  @override
  Widget build(BuildContext context) =>
      TitleFactsBuilder(item: item, builder: _build);

  Widget _build(BuildContext context, TitleFacts facts) {
    final theme = Theme.of(context);
    final l = context.l10n;
    final d = KDensity.of(context);
    final meta = titleFactsLine(l, item, facts, lead: subtitle);
    final overview = item.overview;
    return Padding(
      padding: EdgeInsets.all(d.isTv ? 14 : 18),
      child: Column(
        key: const ValueKey('card-preview'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // DSN-037: stills of the title, if the device has two or more.
          PreviewStillsStrip(
            item: item,
            withBackdrop: !backdropShown,
            // The TV plaque follows the focus at once: wait for it to rest.
            delay: backdropShown ? previewStillsRestDelay : Duration.zero,
          ),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge,
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium,
            ),
          ],
          if (overview != null && overview.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              overview,
              maxLines: overviewLines,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: KColors.textPrimary.withValues(alpha: .82),
              ),
            ),
          ],
          if (progress case final p?) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: p.clamp(0, 1),
                minHeight: 4,
                color: KColors.accent,
                backgroundColor: KColors.overlay(.18),
              ),
            ),
          ],
          if (onPlay != null || onDetails != null) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onPlay case final play?)
                  FilledButton.icon(
                    key: const ValueKey('card-preview-play'),
                    onPressed: play,
                    style: FilledButton.styleFrom(
                      backgroundColor: KColors.accent,
                      foregroundColor: KColors.onAccent,
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                    label: Text(l.commonPlay),
                  ),
                if (onDetails case final open?)
                  TextButton(
                    key: const ValueKey('card-preview-details'),
                    onPressed: open,
                    style: TextButton.styleFrom(
                      foregroundColor: KColors.textPrimary,
                      backgroundColor: KColors.overlay(.1),
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text(l.homeDetails),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
