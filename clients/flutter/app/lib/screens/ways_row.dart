// SPDX-License-Identifier: MPL-2.0
//
// Where a file is (LIB-034): the same film may be on the user's server, on a
// share and in a cloud at once. That is one version, and the player takes
// the best place by itself; this row in the technical info names the places
// and plays from the one that is pressed. Nothing is shown for a file that
// is in one place.

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/source_text.dart' show sourceTwinPlace;
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'library_lists_ui.dart' show libraryListsOf;
import 'playback.dart' show playVideo;

/// «Где лежит» of [item]: the places of [version], or of the version the
/// item plays when the page has not read them.
class WaysRow extends StatefulWidget {
  const WaysRow({
    super.key,
    required this.item,
    required this.labelWidth,
    this.version,
  });

  final LibraryItem item;
  final MediaVersion? version;
  final double labelWidth;

  @override
  State<WaysRow> createState() => _WaysRowState();
}

class _WaysRowState extends State<WaysRow> {
  List<MediaWay> _read = const [];
  String? _asked;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ask();
  }

  @override
  void didUpdateWidget(WaysRow old) {
    super.didUpdateWidget(old);
    _ask();
  }

  Future<void> _ask() async {
    final item = widget.item;
    if (widget.version != null || _asked == item.id) return;
    _asked = item.id;
    _read = const [];
    if (item.kind != ItemKind.movie && item.kind != ItemKind.episode) return;
    final lists = libraryListsOf(context);
    if (lists == null) return;
    try {
      final versions = await lists.versions(item.id);
      final plays = versions.where((v) => v.isDefault).firstOrNull;
      if (!mounted || _asked != item.id || plays == null) return;
      setState(() => _read = plays.ways);
    } catch (e) {
      debugPrint('Places of ${item.id} not read: $e');
    }
  }

  Future<void> _play(MediaWay way) async {
    final item = widget.item;
    final library = Services.read(context).library;
    final start = resumePositionMs(await library.progress(item.id));
    if (!mounted) return;
    await playVideo(
      context,
      item.withFile(
        way.filePath,
        streamUri: way.streamUri,
        unplayable: item.unplayable,
        versionCount: 1,
      ),
      startPositionMs: start,
    );
  }

  /// Two servers of one name differ by their address (BUG-817).
  static String _place(BuildContext context, MediaWay way) {
    final l = context.l10n;
    final services = Services.of(context);
    final source = services.managedSource(way.sourceId);
    final twin = source == null
        ? null
        : sourceTwinPlace(l, source, services.managedSources);
    return [
      l.placeName(way.sourceName),
      ?twin?.replaceFirst(RegExp(r'^\w+://'), ''),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final ways = widget.version?.ways ?? _read;
    if (ways.length < 2) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('detail-ways'),
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: widget.labelWidth,
            child: Text(
              context.l10n.detailTechWays,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: KColors.textTertiary),
            ),
          ),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final w in ways)
                  KButton(
                    key: ValueKey('way-${w.id}'),
                    icon: Icons.play_arrow_rounded,
                    label: _place(context, w),
                    onPressed: () => _play(w),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
