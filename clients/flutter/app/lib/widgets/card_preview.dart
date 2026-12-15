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
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import 'format.dart';
import 'preview_stills.dart';

/// Content of the preview popup of [item].
class KItemPreview extends StatefulWidget {
  const KItemPreview({
    super.key,
    required this.item,
    this.onPlay,
    this.onDetails,
    this.progress,
    this.subtitle,
    this.backdropShown = false,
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

  @override
  State<KItemPreview> createState() => _KItemPreviewState();
}

class _KItemPreviewState extends State<KItemPreview> {
  /// Details of the last titles previewed (genres, runtime, ratings).
  static final _cache = <String, ItemDetails>{};
  ItemDetails? _details;

  @override
  void initState() {
    super.initState();
    _details = _cache[widget.item.id];
    if (_details == null) _load();
  }

  Future<void> _load() async {
    final services = context.getInheritedWidgetOfExactType<Services>();
    if (services?.notifier?.library case final LibraryDetails library) {
      await _read(library);
    }
  }

  Future<void> _read(LibraryDetails library) async {
    final id = widget.item.id;
    try {
      final d = await library.details(id);
      if (_cache.length > 64) _cache.remove(_cache.keys.first);
      _cache[id] = d;
      if (mounted) setState(() => _details = d);
    } catch (_) {
      // The preview shows what the item row has.
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    final d = KDensity.of(context);
    final item = widget.item;
    final details = _details;
    final rating = details?.ratings.firstOrNull;
    final meta = [
      if (widget.subtitle case final s?)
        s
      else if (item.year case final y?)
        '$y',
      if (details != null && details.genres.isNotEmpty)
        details.genres.take(2).join(', '),
      formatRuntime(l, details?.runtimeMs ?? item.durationMs),
      if (rating != null) '★ ${rating.value.toStringAsFixed(1)}',
    ].where((s) => s.isNotEmpty).join('  ·  ');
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
            withBackdrop: !widget.backdropShown,
            // The TV plaque follows the focus at once: wait for it to rest.
            delay: widget.backdropShown
                ? previewStillsRestDelay
                : Duration.zero,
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
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: KColors.textPrimary.withValues(alpha: .82),
              ),
            ),
          ],
          if (widget.progress case final p?) ...[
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
          if (widget.onPlay != null || widget.onDetails != null) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.onPlay case final play?)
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
                if (widget.onDetails case final open?)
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
