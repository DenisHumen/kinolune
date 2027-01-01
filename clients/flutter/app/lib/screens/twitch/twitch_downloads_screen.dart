// SPDX-License-Identifier: MPL-2.0
//
// The Twitch downloads list (TWI-017, full builds only): state, progress
// and pause / resume / cancel / retry / remove of every download. Refreshes
// once a second while it is open.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent;

import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_downloads.dart';
import '../../widgets/cards.dart';
import '../../widgets/thing_row.dart';
import '../../widgets/undo_snack.dart';
import 'stream_parts.dart';

class TwitchDownloadsScreen extends StatefulWidget {
  const TwitchDownloadsScreen({
    super.key,
    this.refresh = const Duration(seconds: 1),
  });

  final Duration refresh;

  @override
  State<TwitchDownloadsScreen> createState() => _TwitchDownloadsScreenState();
}

class _TwitchDownloadsScreenState extends State<TwitchDownloadsScreen> {
  List<TwitchDownloadItem>? _items;
  Timer? _timer;

  TwitchDownloads? get _downloads => Services.read(context).twitchDownloads;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.refresh, (_) => unawaited(_load()));
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final items = await _downloads?.list() ?? const <TwitchDownloadItem>[];
    if (mounted) setState(() => _items = items);
  }

  /// Jobs removed from the list while «Отменить» is offered (QA-015).
  final _removing = <int>{};

  Future<void> _act(TwitchDownloadItem item, TwitchDownloadAction a) async {
    final downloads = _downloads;
    if (a == TwitchDownloadAction.remove) {
      // At once, with «Отменить»; the job goes when the snack bar closes.
      final l = context.l10n;
      setState(() => _removing.add(item.jobId));
      final undone = await showUndoSnack(
        ScaffoldMessenger.maybeOf(context),
        message: l.twitchDownloadRemoved,
        undoLabel: l.commonUndo,
      );
      if (!undone) await downloads?.control(item.jobId, a);
      if (!mounted) return;
      setState(() => _removing.remove(item.jobId));
    } else {
      await downloads?.control(item.jobId, a);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final items = _items;
    return StreamPage(
      key: const ValueKey('twitch-downloads-page'),
      title: l.twitchDownloads,
      measure: 920,
      children: [
        if (items == null)
          const RowShapes()
        else if (items.isEmpty)
          EmptyState(
            icon: Icons.download_for_offline_outlined,
            picture: PaCrescent(size: d.isTv ? 96 : 120),
            title: l.twitchDownloadsEmpty,
          ),
        for (final item in items ?? const <TwitchDownloadItem>[])
          if (!_removing.contains(item.jobId))
            Padding(
              padding: EdgeInsets.only(
                left: d.pageInsets.left - 12,
                right: d.pageInsets.right - 12,
              ),
              child: _DownloadTile(item: item, onAction: (a) => _act(item, a)),
            ),
      ],
    );
  }
}

/// Opens the queue of downloads.
Future<void> openTwitchDownloads(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const TwitchDownloadsScreen()));

String _stateLabel(AppLocalizations l, TwitchDownloadState s) => switch (s) {
  TwitchDownloadState.queued => l.twitchDownloadQueued,
  TwitchDownloadState.waiting => l.twitchDownloadWaiting,
  TwitchDownloadState.running => l.twitchDownloadRunning,
  TwitchDownloadState.paused => l.twitchDownloadPaused,
  TwitchDownloadState.retrying => l.twitchDownloadRetrying,
  TwitchDownloadState.done => l.twitchDownloadDone,
  TwitchDownloadState.failed => l.twitchDownloadFailed,
  TwitchDownloadState.cancelled => l.twitchDownloadCancelled,
};

(IconData, String) _action(
  AppLocalizations l,
  TwitchDownloadAction a,
) => switch (a) {
  TwitchDownloadAction.pause => (Icons.pause_rounded, l.twitchDownloadPause),
  TwitchDownloadAction.resume => (
    Icons.play_arrow_rounded,
    l.twitchDownloadResume,
  ),
  TwitchDownloadAction.cancel ||
  TwitchDownloadAction.stop => (Icons.close_rounded, l.twitchDownloadCancel),
  TwitchDownloadAction.retry => (Icons.refresh_rounded, l.twitchDownloadRetry),
  TwitchDownloadAction.remove => (
    Icons.delete_outline_rounded,
    l.twitchDownloadRemove,
  ),
};

String _size(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB']; // l10n-ignore
  var v = bytes.toDouble();
  var u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return '${v.toStringAsFixed(u == 0 ? 0 : 1)} ${units[u]}';
}

/// The same row as in Downloads: the ring on its sign runs as far as the
/// download, the state in words, what can be done at the end.
class _DownloadTile extends StatelessWidget {
  const _DownloadTile({required this.item, required this.onAction});

  final TwitchDownloadItem item;
  final void Function(TwitchDownloadAction) onAction;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final failed = item.state == TwitchDownloadState.failed;
    final moving =
        item.state.isActive || item.state == TwitchDownloadState.paused;
    return ThingRow(
      key: ValueKey('twitch-download-${item.jobId}'),
      picture: ThingPicture(
        icon: switch (item.state) {
          TwitchDownloadState.done => Icons.check_rounded,
          TwitchDownloadState.paused => Icons.pause_rounded,
          TwitchDownloadState.failed => Icons.priority_high_rounded,
          TwitchDownloadState.cancelled => Icons.close_rounded,
          TwitchDownloadState.queued ||
          TwitchDownloadState.waiting => Icons.schedule_rounded,
          TwitchDownloadState.running ||
          TwitchDownloadState.retrying => Icons.arrow_downward_rounded,
        },
        progress: moving ? item.progress : null,
        busy: item.state == TwitchDownloadState.running,
        tone: failed ? KColors.statusWarning : null,
      ),
      title: item.file ?? 'v${item.videoId}', // l10n-ignore
      detail: [
        _stateLabel(l, item.state),
        ?item.partLabel,
        if (item.bytesDone > 0) _size(item.bytesDone),
        ?twitchJobTrouble(l, waitingFor: item.waitingFor, error: item.error),
      ].join(' · '),
      detailLines: failed ? 3 : 2,
      actions: [
        for (final a in item.actions)
          RowButton(
            key: ValueKey('twitch-download-${item.jobId}-${a.name}'),
            icon: _action(l, a).$1,
            label: _action(l, a).$2,
            onPressed: () => onAction(a),
          ),
      ],
    );
  }
}
