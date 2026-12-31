// SPDX-License-Identifier: MPL-2.0
//
// "Download for offline" in the item pages and menus (NET-019): the
// button with the state of the item's copy, the version picker, the
// season / album / playlist actions and the delete confirmation.

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../screens/detail_actions.dart' show DetailRoundButton;
import 'offline_downloads.dart';
import '../widgets/k_overlays.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/k_waiting.dart';
import '../widgets/long_press_menu.dart';

/// `700 MB`, `4.2 GB`, `8 TB`: decimal units, as on the film's page and in «Files»
/// (BUG-184: one file was 743 MB there and 708 MB here).
String formatOfflineSize(AppLocalizations l, Locale locale, int bytes) {
  final tag = locale.toLanguageTag();
  const gb = 1000 * 1000 * 1000;
  if (bytes >= 1000 * gb) {
    return l.detailSizeTb(NumberFormat('0.#', tag).format(bytes / gb / 1000));
  }
  if (bytes >= gb) {
    return l.detailSizeGb(NumberFormat('0.#', tag).format(bytes / gb));
  }
  return l.detailSizeMb(NumberFormat('0', tag).format(bytes / 1e6));
}

/// `45 %` in the locale's format.
String formatOfflinePercent(Locale locale, double fraction) =>
    NumberFormat.percentPattern(locale.toLanguageTag()).format(fraction);

/// One line about the state of a download; [settings] tell "waits for
/// Wi-Fi" from "no connection" and how much space is kept free.
String offlineStateText(
  AppLocalizations l,
  Locale locale,
  OfflineDownload d,
  OfflineSettings settings,
) => switch (d.state) {
  OfflineState.queued => l.offlineStateQueued,
  OfflineState.waiting || OfflineState.paused => switch (d.waitingFor) {
    'network' when settings.wifiOnly => l.offlineStateWaitingWifi,
    'network' => l.offlineStateWaitingNetwork,
    // Other downloads go first.
    'limit' => l.offlineStateQueued,
    'disk_unavailable' => l.offlineStateWaitingDisk,
    'disk_reserve' when settings.reserveBytes != null =>
      l.offlineStateWaitingReserve(
        formatOfflineSize(l, locale, settings.reserveBytes!),
      ),
    'disk_reserve' ||
    'quota' ||
    'too_large' ||
    'resources' => l.offlineStateWaitingSpace,
    _ when d.state == OfflineState.paused => l.offlineStatePaused,
    _ => l.offlineStateWaiting,
  },
  OfflineState.running when d.preparing != null => l.offlineStatePreparing,
  OfflineState.running when d.stalled => l.offlineStateRetrying,
  OfflineState.running => l.offlineStateRunning,
  OfflineState.retrying => l.offlineStateRetrying,
  OfflineState.failed => _failedText(l, d),
  OfflineState.cancelled => l.offlineStateCancelled,
  OfflineState.done => d.watched ? l.offlineStateWatched : l.offlineStateDone,
};

/// Why a download failed, by the code the core's error starts with
/// (pa-offline, copy.rs).
String _failedText(AppLocalizations l, OfflineDownload d) =>
    switch ((d.error ?? '').split(':').first) {
      'source_missing' => l.offlineFailedMissing,
      'auth' => l.offlineFailedAuth,
      'denied' => l.offlineFailedDenied,
      'source unavailable' => l.offlineFailedUnavailable,
      'source' ||
      'unsupported' when d.optimizeKbps != null => l.offlineFailedServer,
      _ => l.offlineStateFailed,
    };

(IconData, String) offlineActionLook(AppLocalizations l, OfflineAction a) =>
    switch (a) {
      OfflineAction.pause => (Icons.pause_rounded, l.offlineActionPause),
      OfflineAction.resume => (Icons.play_arrow_rounded, l.offlineActionResume),
      OfflineAction.cancel => (Icons.close_rounded, l.offlineActionCancel),
      OfflineAction.retry => (Icons.refresh_rounded, l.offlineActionRetry),
      OfflineAction.remove => (Icons.clear_all_rounded, l.offlineActionRemove),
      OfflineAction.delete => (
        Icons.delete_outline_rounded,
        l.offlineActionDelete,
      ),
    };

/// The item is on a network source: a copy makes sense.
bool offlineCapable(LibraryItem item) => item.streamUri != null;

String _errorText(AppLocalizations l, OfflineException e) => switch (e.code) {
  'no_space' => l.offlineErrorNoSpace,
  'local' => l.offlineErrorLocal,
  'unplayable' => l.offlineErrorUnplayable,
  'busy' => l.offlineErrorBusy,
  _ => l.offlineErrorGeneric,
};

void _say(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
    ?..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// The download of [itemIds] to wait for when every one of them is here or
/// on its way (BUG-486): there is nothing left to queue.
OfflineDownload? offlineUnderWay(
  OfflineController offline,
  Iterable<String> itemIds,
) {
  OfflineDownload? active;
  for (final id in itemIds) {
    final d = offline.stateOf(id);
    if (d != null && d.state.isActive) {
      // The one that runs says more than the ones behind it.
      if (active == null || d.state == OfflineState.running) active = d;
    } else if (d?.state != OfflineState.done) {
      return null;
    }
  }
  return active;
}

/// Queues [itemIds] and tells the result; what is on its way already is
/// said, not queued again.
Future<void> runOfflineDownloads(
  BuildContext context,
  List<String> itemIds,
) async {
  final offline = Services.read(context).offline;
  if (offline == null) return;
  if (offlineUnderWay(offline, itemIds) case final d?) {
    _say(
      context,
      offlineStateText(
        context.l10n,
        Localizations.localeOf(context),
        d,
        offline.settings,
      ),
    );
    return;
  }
  await runOfflineDownload(context, (o) => o.downloadItems(itemIds));
}

/// Runs a download action and tells the result in a snackbar.
Future<void> runOfflineDownload(
  BuildContext context,
  Future<int> Function(OfflineController offline) start,
) async {
  final offline = Services.read(context).offline;
  if (offline == null) return;
  final l = context.l10n;
  try {
    final n = await start(offline);
    if (context.mounted) _say(context, l.offlineQueued(n));
  } on OfflineException catch (e) {
    if (context.mounted) _say(context, _errorText(l, e));
  } catch (e) {
    debugPrint('Download not started: $e');
    if (context.mounted) _say(context, l.offlineErrorGeneric);
  }
}

/// `8`, `4`: Mbit/s of a bit rate in kbit/s.
String _mbps(int kbps) => (kbps / 1000).toStringAsFixed(0);

/// Picture height of an optimized copy at [kbps] (the server's rule:
/// 1080p at 8 Mbit/s, 720p below).
int _optimizedHeight(int kbps) => kbps >= 8000 ? 1080 : 720;

/// The download sheet of a title on a Kinolune server (SRV-012): the
/// original, or an optimized copy at 8 or 4 Mbit/s. Returns 0 for the
/// original, the bit rate for a copy, null when dismissed.
Future<int?> chooseOfflineQuality(
  BuildContext context, {
  int? durationMs,
  int? originalBytes,
}) {
  final l = context.l10n;
  final locale = Localizations.localeOf(context);
  return showKForm<int>(
    context: context,
    builder: (context) => FormWindow(
      key: const ValueKey('offline-quality-sheet'),
      title: l.offlineQualityTitle,
      padded: false,
      children: [
        ThingRow(
          key: const ValueKey('offline-quality-original'),
          autofocus: KDensity.of(context).isTv,
          picture: const ThingPicture(icon: Icons.high_quality_outlined),
          title: l.offlineQualityOriginal,
          detail: [
            l.offlineQualityOriginalHint,
            if (originalBytes != null && originalBytes > 0)
              formatOfflineSize(l, locale, originalBytes),
          ].join(' · '),
          onTap: () => Navigator.pop(context, 0),
        ),
        for (final kbps in offlineOptimizeBitrates)
          ThingRow(
            key: ValueKey('offline-quality-$kbps'),
            picture: const ThingPicture(icon: Icons.compress_rounded),
            title: l.offlineQualityOptimized(_mbps(kbps)),
            detail: durationMs != null && durationMs > 0
                ? l.offlineQualityOptimizedHint(
                    '${_optimizedHeight(kbps)}',
                    formatOfflineSize(l, locale, durationMs * kbps ~/ 8),
                  )
                : '${_optimizedHeight(kbps)}p',
            onTap: () => Navigator.pop(context, kbps),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: FormNote(l.offlineQualityNote, gap: 6),
        ),
      ],
    ),
  );
}

/// Downloads [item] (a movie, an episode, a track, or every episode of a
/// show); a movie with several versions asks which one, and a title on a
/// Kinolune server asks for the original or an optimized copy (SRV-012).
Future<void> downloadItem(
  BuildContext context,
  LibraryItem item, {
  List<MediaVersion> versions = const [],
}) async {
  int? version;
  final playable = versions.where((v) => v.unplayable == null).toList();
  if (playable.length > 1) {
    final chosen = await showKForm<MediaVersion>(
      context: context,
      builder: (context) => FormWindow(
        key: const ValueKey('offline-version-dialog'),
        title: context.l10n.offlineChooseVersion,
        padded: false,
        children: [
          for (final (i, v) in playable.indexed)
            ThingRow(
              key: ValueKey('offline-version-${v.id}'),
              autofocus: i == 0 && KDensity.of(context).isTv,
              picture: const ThingPicture(icon: Icons.movie_outlined),
              title: v.label,
              detail: formatOfflineSize(
                context.l10n,
                Localizations.localeOf(context),
                v.sizeBytes,
              ),
              onTap: () => Navigator.pop(context, v),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    version = int.tryParse(chosen.id);
  }
  if (!context.mounted) return;
  int? optimize;
  final offline = Services.read(context).offline;
  if (offline != null &&
      item.kind != ItemKind.track &&
      await offline.canOptimize(OfflineTarget.item(item.id))) {
    if (!context.mounted) return;
    final size = version == null
        ? (playable.isEmpty ? null : playable.first.sizeBytes)
        : playable
              .where((v) => int.tryParse(v.id) == version)
              .firstOrNull
              ?.sizeBytes;
    final quality = await chooseOfflineQuality(
      context,
      durationMs: item.durationMs,
      originalBytes: size,
    );
    if (quality == null || !context.mounted) return;
    if (quality > 0) optimize = quality;
  }
  if (!context.mounted) return;
  await runOfflineDownload(
    context,
    (o) => o.download(
      OfflineTarget.item(
        item.id,
        versionFileId: version,
        optimizeKbps: optimize,
      ),
    ),
  );
}

/// Asks, then deletes the copy (and downloads) of an item.
Future<void> confirmDeleteDownload(
  BuildContext context,
  String itemId,
  String title,
) async {
  final l = context.l10n;
  final ok = await confirmDestructive(
    context,
    title: l.offlineDeleteTitle,
    message: l.offlineDeleteBody(title),
    confirmLabel: l.offlineDeleteConfirm,
    confirmKey: const ValueKey('offline-delete-confirm'),
  );
  if (!ok || !context.mounted) return;
  await Services.read(context).offline?.deleteItem(itemId);
}

/// The look of «Скачать» for [item] now: its icon and label, following
/// the copy (queued, 45 %, paused, waiting, failed, downloaded). Every state
/// has its own icon, so the movie page's round button (DSN-038,
/// screens/detail_actions.dart) shows it without its tooltip (a TV has
/// none); the label is its tooltip, its screen reader name and the note
/// of the «•••» entry.
(IconData, String) offlineItemLook(
  BuildContext context,
  OfflineController offline,
  LibraryItem item,
) {
  final l = context.l10n;
  final locale = Localizations.localeOf(context);
  final d = offline.stateOf(item.id);
  if (d == null || d.state == OfflineState.cancelled) {
    return (Icons.download_outlined, l.offlineDownload);
  }
  final text = offlineStateText(l, locale, d, offline.settings);
  return switch (d.state) {
    OfflineState.done => (Icons.download_done_rounded, l.offlineDownloaded),
    OfflineState.running when d.preparing != null => (
      Icons.downloading_rounded,
      l.offlineStatePreparing,
    ),
    OfflineState.running when d.stalled => (Icons.wifi_off_rounded, text),
    OfflineState.running => (
      Icons.downloading_rounded,
      l.offlineDownloading(formatOfflinePercent(locale, d.progress ?? 0)),
    ),
    OfflineState.failed => (Icons.error_outline_rounded, text),
    OfflineState.paused when d.waitingFor == null || d.waitingFor == 'user' => (
      Icons.pause_circle_outline_rounded,
      text,
    ),
    OfflineState.queued => (Icons.schedule_rounded, text),
    OfflineState.retrying => (Icons.refresh_rounded, text),
    _ when d.waitingFor == 'network' => (Icons.wifi_off_rounded, text),
    _ => (Icons.hourglass_top_rounded, text),
  };
}

/// What «Скачать» does for [item] now: queues it, retries a failed copy,
/// offers to delete a finished one, or the actions of a running one.
Future<void> offlineItemAction(
  BuildContext context,
  OfflineController offline,
  LibraryItem item, {
  List<MediaVersion> versions = const [],
}) {
  final d = offline.stateOf(item.id);
  return switch (d?.state) {
    null ||
    OfflineState.cancelled => downloadItem(context, item, versions: versions),
    OfflineState.failed => offline.control(d!, OfflineAction.retry),
    OfflineState.done => confirmDeleteDownload(context, item.id, item.title),
    _ => _activeMenu(context, offline, d!),
  };
}

Future<void> _activeMenu(
  BuildContext context,
  OfflineController offline,
  OfflineDownload d,
) async {
  final l = context.l10n;
  final action = await showKSheet<OfflineAction>(
    context: context,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, a) in d.actions.indexed)
              ThingRow(
                key: ValueKey('offline-sheet-${a.name}'),
                autofocus: i == 0,
                picture: ThingPicture(icon: offlineActionLook(l, a).$1),
                title: offlineActionLook(l, a).$2,
                onTap: () => Navigator.pop(context, a),
              ),
          ],
        ),
      ),
    ),
  );
  if (action != null) await offline.control(d, action);
}

/// A small mark on an episode or track: downloaded, downloading with its
/// progress, or waiting. Nothing for items without a copy.
class OfflineBadge extends StatelessWidget {
  const OfflineBadge({
    super.key,
    required this.itemId,
    this.size = 18,
    this.onArt = false,
    this.padding = EdgeInsets.zero,
  });

  final String itemId;
  final double size;

  /// Over a picture: on a dark disc, or a light still hides the mark
  /// (BUG-304).
  final bool onArt;

  /// Around the mark, only when there is one.
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final offline = Services.of(context).offline;
    if (offline == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: offline,
      builder: (context, _) {
        final d = offline.stateOf(itemId);
        if (d == null) return const SizedBox.shrink();
        final color = onArt ? KColors.onArt : KColors.accent;
        final icon = switch (d.state) {
          OfflineState.done => Icons.download_done_rounded,
          // A ring at 0 % is not seen.
          OfflineState.queued => Icons.schedule_rounded,
          OfflineState.paused => Icons.pause_rounded,
          OfflineState.waiting => Icons.hourglass_top_rounded,
          OfflineState.running || OfflineState.retrying => null,
          OfflineState.failed || OfflineState.cancelled => null,
        };
        if (d.state != OfflineState.done && !d.state.isActive) {
          return const SizedBox.shrink();
        }
        final label = d.state == OfflineState.done
            ? context.l10n.offlineDownloaded
            : offlineStateText(
                context.l10n,
                Localizations.localeOf(context),
                d,
                offline.settings,
              );
        Widget mark = icon != null
            ? Icon(icon, size: size, color: color, semanticLabel: label)
            : Semantics(
                label: label,
                child: KWaiting(size: size, progress: d.progress),
              );
        if (onArt) {
          mark = DecoratedBox(
            decoration: const BoxDecoration(
              color: KColors.scrimStrong,
              shape: BoxShape.circle,
            ),
            child: Padding(padding: const EdgeInsets.all(4), child: mark),
          );
        }
        return Padding(
          key: ValueKey('offline-badge-$itemId'),
          padding: padding,
          child: mark,
        );
      },
    );
  }
}

/// "Download season / album / playlist": queues every network item of
/// [items] in their order. Null (nothing to show) without the core or when
/// every item is local.
Widget? offlineListButton(
  BuildContext context, {
  required Key key,
  required String label,
  required List<LibraryItem> items,
  // DSN-054: one of the round buttons of a page; the ring shows how many of
  // the items are there.
  bool round = false,
}) {
  final offline = Services.of(context).offline;
  final network = [
    for (final i in items)
      if (offlineCapable(i)) i.id,
  ];
  if (offline == null || network.isEmpty) return null;
  return ListenableBuilder(
    key: key,
    listenable: offline,
    builder: (context, _) {
      final done = network.every(
        (id) => offline.stateOf(id)?.state == OfflineState.done,
      );
      final busy = network.any(
        (id) => offline.stateOf(id)?.state.isActive ?? false,
      );
      if (round) {
        final there = network
            .where((id) => offline.stateOf(id)?.state == OfflineState.done)
            .length;
        return DetailRoundButton(
          icon: done ? Icons.download_done_rounded : Icons.download_rounded,
          label: done ? context.l10n.offlineDownloaded : label,
          selected: done,
          progress: busy && !done ? there / network.length : null,
          onPressed: done ? null : () => runOfflineDownloads(context, network),
        );
      }
      return KButton(
        icon: done
            ? Icons.download_done_rounded
            : (busy ? Icons.downloading_rounded : Icons.download_outlined),
        label: done ? context.l10n.offlineDownloaded : label,
        onPressed: done ? null : () => runOfflineDownloads(context, network),
      );
    },
  );
}
