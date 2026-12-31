// SPDX-License-Identifier: MPL-2.0
//
// Downloads (NET-019, UI-018, DSN-054): what can be watched without the
// network first, each with its still; then the queue with live progress
// from the core's event bus (CORE-009) as a ring on the picture, pause /
// resume / cancel / retry for one or all. The space of the download folder
// is one slim line under the title; the folder, Wi-Fi only and
// auto-cleanup («delete watched», a pa-storage retention rule, on by
// default) are in a window behind one button.
//
// LIB-027: files going up to the library on the server or NAS (dropped,
// shared or added here with «Добавить в медиатеку») are listed last, with
// their progress.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../files/library_upload.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../offline/offline_downloads.dart';
import '../offline/offline_ui.dart';
import '../platform/local_path.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/undo_snack.dart';
import '../platform/folder_access.dart';
import 'routes.dart' show openItem;
import '../widgets/form_window.dart';
import '../widgets/format.dart';
import '../widgets/thing_row.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/work_page.dart';

/// Choices of "delete watched": never, right away, after N days.
const offlineDeleteWatchedOptions = <int?>[null, 0, 1, 7, 30];

String offlineDeleteWatchedLabel(AppLocalizations l, int? days) =>
    switch (days) {
      null => l.offlineDeleteWatchedNever,
      0 => l.offlineDeleteWatchedNow,
      final n => l.offlineDeleteWatchedDays(n),
    };

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  /// Entries removed from the list while «Отменить» is offered (QA-015).
  final _removing = <String>{};

  /// «Убрать из списка»: the entry goes at once; the core forgets it when
  /// the snack bar closes without «Отменить».
  Future<void> _remove(OfflineController offline, OfflineDownload d) async {
    final l = context.l10n;
    setState(() => _removing.add(d.itemId));
    final undone = await showUndoSnack(
      ScaffoldMessenger.maybeOf(context),
      message: l.offlineRemoved,
      undoLabel: l.commonUndo,
    );
    if (!undone) await offline.control(d, OfflineAction.remove);
    if (mounted) setState(() => _removing.remove(d.itemId));
  }

  /// The core tells when a download starts, not that its reason to wait or
  /// the free space changed (another program took it): while something
  /// waits, the page asks (BUG-357).
  static const _askEvery = Duration(seconds: 10);
  Timer? _ask;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final offline = Services.read(context).offline;
      if (offline != null) unawaited(offline.cleanup());
    });
    _ask = Timer.periodic(_askEvery, (_) {
      final offline = Services.read(context).offline;
      if (offline != null &&
          offline.queue.any((d) => d.state == OfflineState.waiting)) {
        unawaited(offline.refresh());
      }
    });
  }

  @override
  void dispose() {
    _ask?.cancel();
    super.dispose();
  }

  /// The folder, the cleanup and uploads are settings: a profile that needs
  /// the parent PIN for Settings does not get them here (BUG-189).
  static bool _locked(BuildContext context) =>
      Services.of(context).profileControl.settingsLocked;

  List<OfflineDownload> _shown(List<OfflineDownload> list) => [
    for (final i in list)
      if (!_removing.contains(i.itemId)) i,
  ];

  /// Opens the page of what was downloaded.
  Future<void> _open(OfflineDownload d) async {
    final library = Services.read(context).library;
    final item = await library.item(d.itemId);
    if (item == null || !mounted) return;
    final show = switch (item.showId) {
      final id? => await library.item(id),
      null => null,
    };
    if (mounted) openItem(context, item, show: show);
  }

  Future<void> _settings(OfflineController offline) => showKForm<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: offline,
      builder: (context, _) => FormWindow(
        title: context.l10n.downloadsSettings,
        lead: context.l10n.offlineSettingsSubtitle,
        padded: false,
        cancelLabel: context.l10n.commonDone,
        children: OfflineSettingsSection.rows(context, offline),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final offline = services.offline;
    return ListenableBuilder(
      listenable: Listenable.merge([?offline, ?services.filesControl]),
      builder: (context, _) => _page(context, offline),
    );
  }

  Widget _page(BuildContext context, OfflineController? offline) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final files = Services.of(context).filesControl;
    final locked = _locked(context);
    final uploads = files != null && files.libraryUploads.isNotEmpty && !locked;
    final queue = offline == null
        ? const <OfflineDownload>[]
        : _shown(offline.queue);
    final copies = offline == null
        ? const <OfflineDownload>[]
        : _shown(offline.copies);
    final empty = queue.isEmpty && copies.isEmpty;
    return WorkPage(
      key: const ValueKey('downloads-page'),
      title: l.offlineScreenTitle,
      under: offline == null
          ? null
          : ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: DownloadsSpaceLine(offline: offline),
            ),
      actions: [
        if (offline != null && !locked)
          RowButton(
            key: const ValueKey('downloads-settings'),
            icon: Icons.tune_rounded,
            label: l.downloadsSettings,
            filled: true,
            // Nothing else to stand on: the remote starts here.
            autofocus: d.isTv && empty,
            onPressed: () => unawaited(_settings(offline)),
          ),
        // No file pickers on a TV: files come from a phone or a computer.
        if (files != null && !d.isTv && !locked) const AddToLibraryButton(),
      ],
      slivers: [
        SliverList.list(
          children: [
            // Ready to watch first, then what is on its way.
            if (offline != null && !empty)
              ..._lists(context, offline, queue, copies),
            if (uploads) LibraryUploadsSection(files: files),
            if (offline == null && !uploads)
              WorkEmpty(
                key: const ValueKey('downloads-unavailable'),
                icon: Icons.download_for_offline_outlined,
                title: l.offlineUnavailable,
              )
            else if (offline != null && empty && !uploads)
              WorkEmpty(
                key: const ValueKey('downloads-empty'),
                icon: Icons.download_for_offline_outlined,
                title: l.downloadsEmptyTitle,
                message: l.offlineEmpty,
              ),
          ],
        ),
      ],
    );
  }

  List<Widget> _lists(
    BuildContext context,
    OfflineController offline,
    List<OfflineDownload> queue,
    List<OfflineDownload> copies,
  ) {
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final watched = offline.watchedCopies;
    // On a TV the remote starts on the first row.
    var first = KDensity.of(context).isTv;
    bool takeFocus() {
      final f = first;
      first = false;
      return f;
    }

    void act(OfflineDownload item, OfflineAction a) {
      switch (a) {
        case OfflineAction.delete:
          unawaited(confirmDeleteDownload(context, item.itemId, item.title));
        case OfflineAction.remove:
          unawaited(_remove(offline, item));
        default:
          unawaited(offline.control(item, a));
      }
    }

    Widget tile(OfflineDownload item) => _DownloadTile(
      item: item,
      settings: offline.settings,
      autofocus: takeFocus(),
      onOpen: () => unawaited(_open(item)),
      onAction: (a) => act(item, a),
    );

    Widget? bulk;
    if (offline.canPauseAll) {
      bulk = KButton(
        key: const ValueKey('downloads-pause-all'),
        icon: Icons.pause_rounded,
        label: l.downloadsPauseAll,
        onPressed: () => unawaited(offline.pauseAll()),
      );
    } else if (offline.canResumeAll) {
      bulk = KButton(
        key: const ValueKey('downloads-resume-all'),
        icon: Icons.play_arrow_rounded,
        label: l.downloadsResumeAll,
        onPressed: () => unawaited(offline.resumeAll()),
      );
    }

    return [
      if (copies.isNotEmpty) ...[
        RowsHeading(
          l.downloadsReadyTitle,
          key: const ValueKey('downloads-copies-header'),
          count: l.downloadsCopiesSummary(
            copies.length,
            formatOfflineSize(l, locale, OfflineController.bytesOf(copies)),
          ),
        ),
        for (final item in copies) tile(item),
        if (watched.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('downloads-delete-watched-now'),
                icon: Icons.auto_delete_outlined,
                destructive: true,
                label: l.downloadsDeleteWatched(watched.length),
                onPressed: () => _deleteWatched(context, offline, watched),
              ),
            ),
          ),
      ],
      if (queue.isNotEmpty) ...[
        RowsHeading(
          l.downloadsQueueTitle,
          key: const ValueKey('downloads-queue-header'),
          count: '${queue.length}',
          trailing: bulk,
        ),
        for (final item in queue) tile(item),
      ],
    ];
  }

  Future<void> _deleteWatched(
    BuildContext context,
    OfflineController offline,
    List<OfflineDownload> watched,
  ) async {
    final l = context.l10n;
    final size = formatOfflineSize(
      l,
      Localizations.localeOf(context),
      OfflineController.bytesOf(watched),
    );
    final ok = await confirmDestructive(
      context,
      title: l.downloadsDeleteWatchedTitle,
      message: l.downloadsDeleteWatchedBody(watched.length, size),
      confirmLabel: l.offlineDeleteConfirm,
      confirmKey: const ValueKey('downloads-delete-watched-confirm'),
    );
    if (!ok) return;
    final n = await offline.deleteWatched();
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l.downloadsDeletedWatched(n))));
  }
}

/// Little space: less than 2 GiB is free, or less than downloads keep free
/// ([OfflineSettings.reserveBytes], BUG-357).
bool lowDownloadsSpace(int free, int? reserve) =>
    free < (2 << 30) || free < (reserve ?? 0);

/// The space of the download folder as one slim line and one sentence: what
/// the copies take, what is free, when watched ones go (UI-018).
class DownloadsSpaceLine extends StatelessWidget {
  const DownloadsSpaceLine({super.key, required this.offline});

  final OfflineController offline;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    String size(int b) => formatOfflineSize(l, locale, b);
    final s = offline.settings;
    final used = s.usedBytes > 0
        ? s.usedBytes
        : OfflineController.bytesOf(offline.copies);
    final total = s.totalBytes;
    final free = s.availableBytes;
    final volume = total != null && free != null && total > 0;
    final low = volume && lowDownloadsSpace(free, s.reserveBytes);
    final days = s.deleteWatchedAfterDays;
    final style = rowDetailStyle(context);
    return Column(
      key: const ValueKey('downloads-space'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          volume
              ? l.offlineUsage(size(used), size(free))
              : l.offlineUsageNoVolume(size(used)),
          style: style?.copyWith(color: KColors.textPrimary),
        ),
        if (volume) ...[
          const SizedBox(height: 8),
          _SpaceBar(
            used: used,
            other: (total - free - used).clamp(0, total),
            free: free,
          ),
        ],
        const SizedBox(height: 8),
        // Only when it is near: with room for all it explains nothing.
        if (volume)
          if (s.reserveBytes case final kept? when free < kept * 2)
            Text(
              l.downloadsSpaceKept(size(kept)),
              key: const ValueKey('downloads-space-kept'),
              style: style,
            ),
        if (low)
          Row(
            key: const ValueKey('downloads-space-low'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 18,
                color: KColors.statusWarning,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(l.downloadsSpaceLow, style: style)),
            ],
          ),
        Text(
          days == null ? l.downloadsCleanupOff : l.downloadsCleanupRule(days),
          key: const ValueKey('downloads-cleanup-rule'),
          style: style,
        ),
      ],
    );
  }
}

/// Copies, other files and free space of the volume: a slim line, the copies
/// the brightest part of it.
class _SpaceBar extends StatelessWidget {
  const _SpaceBar({
    required this.used,
    required this.other,
    required this.free,
  });

  final int used, other, free;

  @override
  Widget build(BuildContext context) {
    final sum = used + other + free;
    // Flex in thousandths; a non-empty part stays visible.
    int part(int b) =>
        b <= 0 || sum <= 0 ? 0 : (b * 1000 ~/ sum).clamp(8, 1000);
    return Semantics(
      label: [
        context.l10n.downloadsSpaceOther(
          formatOfflineSize(
            context.l10n,
            Localizations.localeOf(context),
            other,
          ),
        ),
      ].join(),
      child: SizedBox(
        key: const ValueKey('downloads-space-bar'),
        height: 5,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, (b, a)) in [
              (used, .95),
              (other, .34),
              (free, .11),
            ].indexed)
              if (part(b) > 0)
                Expanded(
                  flex: part(b),
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(end: i == 2 ? 0 : 2),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: KColors.overlay(a),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

/// Space and settings of the download folder (the Downloads screen and
/// Settings → Downloads).
class OfflineSettingsSection extends StatelessWidget {
  const OfflineSettingsSection({
    super.key,
    required this.offline,
    this.showOpen = false,
  });

  final OfflineController offline;

  /// Adds the "Downloads" row that opens [DownloadsScreen] (Settings).
  final bool showOpen;

  @override
  Widget build(BuildContext context) => SettingsSection(
    key: const ValueKey('settings-section-downloads'),
    icon: Icons.download_for_offline_outlined,
    title: context.l10n.offlineSettingsTitle,
    subtitle: context.l10n.offlineSettingsSubtitle,
    children: rows(context, offline, showOpen: showOpen),
  );

  /// The rows themselves, for the window over «Downloads».
  static List<Widget> rows(
    BuildContext context,
    OfflineController offline, {
    bool showOpen = false,
  }) {
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final s = offline.settings;
    String size(int b) => formatOfflineSize(l, locale, b);
    final usage = s.availableBytes == null
        ? l.offlineUsageNoVolume(size(s.usedBytes))
        : l.offlineUsage(size(s.usedBytes), size(s.availableBytes!));
    final desktop = Platform.isLinux || Platform.isMacOS || Platform.isWindows;
    return [
      if (showOpen)
        SettingsTile(
          key: const ValueKey('settings-downloads-open'),
          icon: Icons.download_outlined,
          title: l.offlineSettingsOpen,
          subtitle: l.offlineSettingsOpenCount(offline.activeCount),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
          ),
        ),
      SettingsTile(
        key: const ValueKey('settings-downloads-folder'),
        icon: Icons.folder_outlined,
        title: l.offlineSettingsFolder,
        subtitle: [
          if (s.folder case final f?) displayFilePath(l, displayLocalPath(f)),
          usage,
        ].join('\n'),
        subtitleLines: 3,
        onTap: desktop ? () => _pickFolder(context, offline) : null,
      ),
      SettingsSwitchTile(
        key: const ValueKey('settings-downloads-wifi'),
        icon: Icons.wifi,
        title: l.offlineSettingsWifiOnly,
        subtitle: l.offlineSettingsWifiOnlyHint,
        value: s.wifiOnly,
        onChanged: (on) {
          unawaited(Services.read(context).setOfflineWifiOnly(on));
        },
      ),
      SettingsChoiceTile<int?>(
        key: const ValueKey('settings-downloads-delete-watched'),
        icon: Icons.auto_delete_outlined,
        title: l.offlineSettingsDeleteWatched,
        value: s.deleteWatchedAfterDays,
        options: offlineDeleteWatchedOptions,
        label: (v) => offlineDeleteWatchedLabel(l, v),
        onChanged: (v) => unawaited(offline.setDeleteWatched(v)),
      ),
    ];
  }

  static Future<void> _pickFolder(
    BuildContext context,
    OfflineController offline,
  ) async {
    final l = context.l10n;
    String? dir;
    try {
      dir = await FolderAccess.instance.pick(
        title: l.offlineSettingsFolderPick,
      );
    } catch (e) {
      debugPrint('Folder picker: $e');
    }
    if (dir == null) return;
    try {
      await offline.setFolder(dir);
    } on OfflineException catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(l.offlineErrorBusy)));
      }
    }
  }
}

/// A copy or a download: its still, the ring while it comes, the words.
class _DownloadTile extends StatefulWidget {
  const _DownloadTile({
    required this.item,
    required this.settings,
    required this.onAction,
    required this.onOpen,
    this.autofocus = false,
  });

  final OfflineDownload item;
  final OfflineSettings settings;
  final void Function(OfflineAction) onAction;

  /// To the page of the title.
  final VoidCallback onOpen;
  final bool autofocus;

  @override
  State<_DownloadTile> createState() => _DownloadTileState();
}

class _DownloadTileState extends State<_DownloadTile> {
  String? _picture;
  String? _asked;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    unawaited(_readPicture());
  }

  @override
  void didUpdateWidget(_DownloadTile old) {
    super.didUpdateWidget(old);
    unawaited(_readPicture());
  }

  /// The still of the episode, the frame of the film, or its poster.
  Future<void> _readPicture() async {
    final id = widget.item.itemId;
    if (_asked == id) return;
    _asked = id;
    final library = Services.read(context).library;
    // A picture next to the file is looked for first (UI-076).
    Future<String?> of(LibraryItem? i) async => [
      i?.backdropUrl,
      await i?.findPoster(),
    ].where((u) => u != null && u.isNotEmpty).firstOrNull;
    String? url;
    try {
      final item = await library.item(id);
      url = await of(item);
      if (item?.showId case final show? when url == null) {
        url = await of(await library.item(show));
      }
    } catch (e) {
      debugPrint('Picture of a download not read: $e');
    }
    if (mounted && _asked == id) setState(() => _picture = url);
  }

  String get _key {
    final item = widget.item;
    return item.jobId != null ? 'j${item.jobId}' : 'c${item.copyId}';
  }

  static Rect? _boxOf(BuildContext context) {
    final box = context.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
  }

  /// What can be done with it, in words.
  Future<void> _menu({Offset? origin, Rect? anchor}) async {
    final item = widget.item;
    final l = context.l10n;
    bool away(OfflineAction a) => a == OfflineAction.delete;
    LongPressMenuAction<VoidCallback> entry(OfflineAction a) {
      final (icon, label) = offlineActionLook(l, a);
      return LongPressMenuAction(
        value: () => widget.onAction(a),
        key: ValueKey('download-$_key-menu-${a.name}'),
        icon: icon,
        label: label,
        destructive: away(a),
      );
    }

    final chosen = await showLongPressMenu<VoidCallback>(
      context,
      label: item.title,
      sectionTitles: [item.title],
      origin: origin,
      anchor: anchor,
      sections: [
        [
          LongPressMenuAction(
            value: widget.onOpen,
            key: ValueKey('download-$_key-menu-open'),
            icon: Icons.play_circle_outline_rounded,
            label: l.downloadsOpenPage,
          ),
          for (final a in item.actions)
            if (!away(a)) entry(a),
        ],
        [
          for (final a in item.actions)
            if (away(a)) entry(a),
        ],
      ],
    );
    if (mounted) chosen?.call();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    String size(int b) => formatOfflineSize(l, locale, b);
    final total = item.bytesTotal;
    final running = item.state == OfflineState.running;
    final done = item.state == OfflineState.done;
    final failed = item.state == OfflineState.failed;
    final share = item.preparing ?? item.progress;
    final bytes = !done && total != null && total > 0;
    final details = [
      // «18 MB of 71 MB · 25%» says itself that it goes on.
      if (!(bytes && running && item.preparing == null && !item.stalled))
        offlineStateText(l, locale, item, widget.settings),
      ?item.version,
      if (item.optimizeKbps case final kbps?)
        l.offlineOptimizedLabel((kbps / 1000).toStringAsFixed(0)),
      if (done)
        size(item.bytesDone)
      else if (bytes)
        l.offlineProgressBytes(size(item.bytesDone), size(total)),
      if (running && share != null && share > 0)
        formatOfflinePercent(locale, share),
    ].join(' · ');
    final key = _key;
    final icon = switch (item.state) {
      OfflineState.done =>
        item.watched ? Icons.check_rounded : Icons.play_arrow_rounded,
      OfflineState.failed => Icons.priority_high_rounded,
      OfflineState.paused => Icons.pause_rounded,
      OfflineState.waiting when item.waitingFor == 'network' =>
        Icons.wifi_off_rounded,
      _ => Icons.arrow_downward_rounded,
    };
    final active = item.state.isActive || item.state == OfflineState.paused;
    return ThingRow(
      key: ValueKey('download-$key'),
      autofocus: widget.autofocus,
      picture: ThingPicture(
        key: ValueKey('download-$key-progress'),
        icon: icon,
        url: _picture ?? '',
        seed: item.itemId,
        aspect: 16 / 9,
        busy: running && share == null,
        // What stands still keeps the ring it has reached.
        progress: active && share != null && (running || share > 0)
            ? share
            : null,
        waiting: active && !running,
        dim: item.watched,
        tone: failed ? KColors.statusProblem : null,
      ),
      title: item.title,
      detail: details,
      detailKey: ValueKey('download-$key-state'),
      onTap: widget.onOpen,
      onMenu: (at) => unawaited(_menu(origin: at)),
      actions: [
        // What is ready is for watching: taking it away is in its menu.
        if (done)
          Builder(
            builder: (context) => RowButton(
              key: ValueKey('download-$key-more'),
              icon: Icons.more_horiz_rounded,
              label: l.commonMore,
              onPressed: () => unawaited(_menu(anchor: _boxOf(context))),
            ),
          )
        else
          for (final a in item.actions)
            RowButton(
              key: ValueKey('download-$key-${a.name}'),
              icon: offlineActionLook(l, a).$1,
              label: offlineActionLook(l, a).$2,
              destructive: a == OfflineAction.delete,
              onPressed: () => widget.onAction(a),
            ),
      ],
    );
  }
}
