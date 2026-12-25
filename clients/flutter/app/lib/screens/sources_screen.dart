// SPDX-License-Identifier: MPL-2.0
//
// The Sources screen (UI-005): every source with its status (online, last
// scan, last error in plain words), indexing progress and actions — rescan,
// check connection, speed test, edit, remove.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../errors/error_view.dart';
import '../errors/friendly_errors.dart';
import '../l10n/l10n.dart';
import '../personal/source_content.dart' show SourceContentMark;
import '../platform/local_path.dart';
import '../services/app_services.dart';
import '../sources/availability.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/availability_status.dart';
import '../widgets/k_panel.dart';
import '../widgets/secret_storage_text.dart' show secretFallbackWhy;
import '../widgets/cards.dart';
import '../widgets/format.dart';
import '../widgets/focusable.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/scan_status.dart';
import 'add_source_dialog.dart';
import 'file_browser_screen.dart';
import 'onboarding_screen.dart' show FindSourcesButton;
import 'smb_setup.dart';
import '../widgets/k_overlays.dart';

class SourcesScreen extends StatefulWidget {
  const SourcesScreen({super.key, this.checkOnOpen = true});

  /// Check every source when the screen opens (tests turn it off).
  final bool checkOnOpen;

  @override
  State<SourcesScreen> createState() => _SourcesScreenState();
}

class _SourcesScreenState extends State<SourcesScreen> {
  final Set<String> _checking = {};

  late bool _toCheck = widget.checkOnOpen;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // UI-076: opened on the first screen: once the sources are known.
    if (_toCheck && Services.of(context).managedSourcesKnown) {
      _toCheck = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkAll());
    }
  }

  Future<void> _checkAll() async {
    if (!mounted) return;
    final services = Services.read(context);
    await services.refreshSources();
    await Future.wait([
      for (final s in services.managedSources)
        if (s.enabled) _check(s.id, quiet: true),
    ]);
  }

  /// Checks a source; the result shows in its status.
  Future<void> _check(String id, {bool quiet = false}) async {
    final services = Services.read(context);
    setState(() => _checking.add(id));
    try {
      await services.checkSource(id);
    } on SourceException catch (e) {
      if (!quiet && mounted) _showError(e);
    } finally {
      if (mounted) setState(() => _checking.remove(id));
    }
  }

  void _showError(SourceException e) => showKDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      content: SizedBox(
        width: 420,
        child: SourceErrorView(code: e.code, detail: e.detail),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: Text(c.l10n.sourcesClose),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final manager = services.sourceManager;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final l = context.l10n;
    final sources = services.managedSources;
    final secretWarning = manager.secretWarning;
    final listError = services.managedSourcesError;
    return Scaffold(
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: ListView(
          padding: EdgeInsets.only(bottom: d.bottomOf(context) + 90),
          children: [
            if (!d.isTv)
              Padding(
                padding: EdgeInsets.only(left: d.pageInsets.left - 8, top: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: l.commonBack,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const BackButtonIcon(),
                  ),
                ),
              ),
            PageTitle(l.sourcesTitle),
            Padding(
              padding: d.pageSides,
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (manager.reduced)
                        _Notice(
                          icon: Icons.info_outline,
                          text: l.sourcesReducedBanner(kAppName),
                        ),
                      // BUG-013: plain words and the fix; the core's own
                      // message (D-Bus, paths) only under «Подробнее».
                      if (secretWarning != null)
                        _Notice(
                          key: const ValueKey('sources-secret-warning'),
                          icon: Icons.lock_outline,
                          text: l.sourcesSecretFallback(
                            secretFallbackWhy(
                              l,
                              services.secretStorage.fallbackKind,
                            ),
                            kAppName,
                          ),
                          details: secretWarning,
                        ),
                      if (listError != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: SourceErrorView(
                            code: listError is SourceException
                                ? listError.code
                                : SourceErrorCode.other,
                            detail: listError is SourceException
                                ? listError.detail
                                : '$listError',
                            fix: ErrorFix.retry,
                            onFix: () => unawaited(services.refreshSources()),
                          ),
                        ),
                      // UI-053: sync through a source that is down waits.
                      const SyncPausedPlate(),
                      if (sources.isEmpty && !services.managedSourcesKnown)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 16),
                          child: Center(
                            child: CircularProgressIndicator(
                              key: ValueKey('sources-waits'),
                            ),
                          ),
                        )
                      else if (sources.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: Text(
                            l.sourcesEmpty,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      for (final s in sources)
                        _SourceCard(
                          key: ValueKey('source-card-${s.id}'),
                          source: s,
                          checking: _checking.contains(s.id),
                          onCheck: () => _check(s.id),
                          onError: _showError,
                        ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          KButton(
                            key: const ValueKey('sources-add'),
                            label: l.addSourceTitle,
                            icon: Icons.add,
                            primary: true,
                            onPressed: () => showAddSourceDialog(context),
                          ),
                          // UI-042: what was found on the network, with a
                          // one-tap «Добавить».
                          const FindSourcesButton(
                            key: ValueKey('sources-find'),
                            primary: false,
                          ),
                        ],
                      ),
                    ],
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

class _Notice extends StatelessWidget {
  const _Notice({
    super.key,
    required this.icon,
    required this.text,
    this.details,
  });

  final IconData icon;
  final String text;

  /// Technical text, folded under «Подробнее».
  final String? details;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: KPanel(
        borderRadius: BorderRadius.circular(KDensity.of(context).panelRadius),
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: KColors.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(text, style: theme.textTheme.bodySmall),
                  if (details case final d? when d.isNotEmpty)
                    ErrorDetails(details: d),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _Online { online, offline, noAccess, unknown, checking, scanning }

enum _SourceAction { rescan, check, speed, edit, remove }

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    super.key,
    required this.source,
    required this.checking,
    required this.onCheck,
    required this.onError,
  });

  final ManagedSource source;
  final bool checking;
  final VoidCallback onCheck;
  final void Function(SourceException e) onError;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final manager = services.sourceManager;
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final l = context.l10n;
    final st = source.status;
    final scanningHere =
        services.scanning && services.scanningSources.contains(source.id);
    final online = scanningHere
        ? _Online.scanning
        : checking
        ? _Online.checking
        : switch (st.online) {
            true => _Online.online,
            false => _Online.offline,
            null => _Online.unknown,
          };

    final session = services.sessionScans[source.id];
    final lastScan = [st.lastScanFinishedAt, session?.at]
        .whereType<DateTime>()
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final rawError =
        st.currentError ??
        (session != null && session.at == lastScan ? session.error : null);

    final lines = <String>[
      source.type == SourceType.local
          ? displayFilePath(l, _displayPath(source.address))
          : playlistDisplay(sourceDisplayAddress(source)),
      if (source.username != null) l.settingsSourceUser(source.username!),
      lastScan == null
          ? l.sourcesNeverScanned
          : l.sourcesLastScan(formatAgo(l, lastScan)),
      if (st.speedBytesPerSec != null && st.latencyMs != null)
        l.sourcesSpeedLine(
          formatSpeed(l, st.speedBytesPerSec!),
          l.sourcesLatencyMs(st.latencyMs!),
        ),
      if (!source.type.indexable)
        l.sourcesNotIndexable
      else if (!source.scanIntoLibrary)
        l.sourcesBrowseOnly
      else if (source.autoScan && !services.sourceManager.reduced)
        l.sourcesAutoScanOn,
      if (source.sync == SourceSyncMode.settings) l.sourcesSyncedSettings,
      if (source.sync == SourceSyncMode.password) l.sourcesSyncedWithPassword,
    ];

    final p = services.scanProgress;
    bool pickFolder(String error) =>
        source.type == SourceType.smb &&
        manager.canBrowseSmb &&
        const {
          SourceErrorCode.shareNotFound,
          SourceErrorCode.pathNotFound,
          SourceErrorCode.notADirectory,
        }.contains(classifySourceMessage(error));

    // DSN-030: a glass card; one visible action (browse the files), the
    // rest in the UI-063 menu behind «Ещё» — also on a right click or a
    // long press anywhere on the card.
    final card = KPanel(
      borderRadius: BorderRadius.circular(d.panelRadius),
      padding: EdgeInsets.all(d.isTv ? 14 : 16),
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: KColors.overlay(.08),
                    shape: BoxShape.circle,
                  ),
                  child: SourceTypeIcon(
                    source.type,
                    size: 22,
                    color: KColors.textPrimary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        source.name,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        sourceTypeLabel(l, source.type),
                        style: theme.textTheme.bodySmall,
                      ),
                      // UI-034: personal media (and music) is marked.
                      SourceContentMark(sourceId: source.id),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // NET-024: the core's monitor keeps the status fresh
                // between checks and scans.
                ListenableBuilder(
                  listenable: services.availability,
                  builder: (context, _) => _StatusChip(
                    _withMonitor(
                      online,
                      services.availability.ofSource(source.id),
                    ),
                  ),
                ),
              ],
            ),
            // UI-053: «Нет доступа к NAS с 14:05», why, and one action
            // while the monitor sees it down (a scan error has its own
            // block below).
            if (rawError == null)
              ListenableBuilder(
                listenable: services.availability,
                builder: (context, _) {
                  final t = services.availability.ofSource(source.id);
                  if (t == null ||
                      checking ||
                      !(t.status == Availability.noAccess ||
                          t.status == Availability.unavailable)) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: AvailabilityStatusRow(target: t),
                  );
                },
              ),
            const SizedBox(height: 10),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(left: 52, bottom: 2),
                child: Text(
                  line,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: KColors.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (rawError != null) ...[
              const SizedBox(height: 8),
              SourceErrorView(
                code: classifySourceMessage(rawError),
                detail: rawError,
                fixKey: ValueKey('source-fix-${source.id}'),
                // UI-044: one «Исправить»; the SMB folder picker below is
                // that action for a wrong share or folder.
                onFix: pickFolder(rawError)
                    ? null
                    : () => runErrorFix(
                        context,
                        sourceErrorFix(classifySourceMessage(rawError)),
                        source: source,
                        retry: () async => onCheck(),
                      ),
              ),
              // UI-028: a wrong share or folder is fixed by picking it.
              if (pickFolder(rawError))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: KButton(
                      key: ValueKey('source-fix-folder-${source.id}'),
                      label: l.sourcesSmbSetupChooseFolder,
                      icon: Icons.folder_open,
                      primary: true,
                      onPressed: () => _fixFolder(context),
                    ),
                  ),
                ),
            ],
            if (scanningHere && p != null) ...[
              const SizedBox(height: 10),
              ScanStatusView(progress: p),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                KButton(
                  key: ValueKey('source-browse-${source.id}'),
                  label: l.browserBrowse,
                  icon: Icons.folder_open_outlined,
                  onPressed: () => openFileBrowser(context, source),
                ),
                KButton(
                  key: ValueKey('source-more-${source.id}'),
                  label: l.commonMore,
                  icon: Icons.more_horiz,
                  onPressed: () => _menu(context),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 12 : 16),
      child: GestureDetector(
        behavior: HitTestBehavior.deferToChild,
        onSecondaryTapUp: (e) => _menu(context, origin: e.globalPosition),
        onLongPressStart: (e) => _menu(context, origin: e.globalPosition),
        child: card,
      ),
    );
  }

  /// The card's menu (UI-063): rescan, check, speed test, edit, remove.
  Future<void> _menu(BuildContext context, {Offset? origin}) async {
    final services = Services.read(context);
    final manager = services.sourceManager;
    final l = context.l10n;
    final chosen = await showLongPressMenu<_SourceAction>(
      context,
      label: source.name,
      origin: origin,
      preview: LongPressMenuPreview(
        aspectRatio: 3,
        art: ColoredBox(
          color: KColors.overlay(.06),
          child: Center(
            child: SourceTypeIcon(
              source.type,
              size: 40,
              color: KColors.textSecondary,
            ),
          ),
        ),
        title: source.name,
        subtitle: sourceTypeLabel(l, source.type),
      ),
      sections: [
        [
          if (source.type.indexable)
            LongPressMenuAction(
              value: _SourceAction.rescan,
              key: const ValueKey('source-menu-rescan'),
              icon: Icons.sync,
              label: l.sourcesRescan,
              enabled: !services.scanning,
            ),
          LongPressMenuAction(
            value: _SourceAction.check,
            key: const ValueKey('source-menu-check'),
            icon: Icons.network_check,
            label: l.sourcesCheck,
            enabled: !checking,
          ),
          if (manager.canSpeedTest)
            LongPressMenuAction(
              value: _SourceAction.speed,
              key: const ValueKey('source-menu-speed'),
              icon: Icons.speed,
              label: l.sourcesSpeedTest,
            ),
        ],
        [
          if (manager.canEdit)
            LongPressMenuAction(
              value: _SourceAction.edit,
              key: const ValueKey('source-menu-edit'),
              icon: Icons.edit_outlined,
              label: l.sourcesEdit,
            ),
          LongPressMenuAction(
            value: _SourceAction.remove,
            key: const ValueKey('source-menu-remove'),
            icon: Icons.delete_outline,
            label: l.settingsRemove,
            enabled: !services.scanning,
            destructive: true,
          ),
        ],
      ],
    );
    if (chosen == null || !context.mounted) return;
    switch (chosen) {
      case _SourceAction.rescan:
        unawaited(services.scan(sourceId: source.id));
      case _SourceAction.check:
        onCheck();
      case _SourceAction.speed:
        await _speedTest(context);
      case _SourceAction.edit:
        await showEditSourceDialog(context, source);
      case _SourceAction.remove:
        await _remove(context);
    }
  }

  /// `file:///a/b` (how the core stores folders) as a native path.
  static String _displayPath(String address) => displayLocalPath(address);

  /// Opens the server's folders (with the stored password), starting where
  /// the core finds the source's current address, and saves the pick.
  Future<void> _fixFolder(BuildContext context) async {
    final services = Services.read(context);
    final parts = splitSmb(source.address);
    if (parts == null) return;
    final place = await showSmbFolderPicker(
      context,
      login: SmbLogin(server: parts.host, sourceId: source.id, smb: source.smb),
      hintShare: parts.share,
      hintFolder: parts.folder,
    );
    if (place == null) return;
    final address =
        'smb://${parts.host}/${place.share}' // l10n-ignore
        '${place.folder.isEmpty ? '' : '/${place.folder}'}';
    try {
      final m = source;
      await services.updateSource(
        m.id,
        SourceDraft(
          type: m.type,
          name: m.name,
          address: address,
          username: m.username,
          smb: m.smb,
          scanIntoLibrary: m.scanIntoLibrary,
          autoScan: m.autoScan,
          sync: m.sync,
        ),
      );
      await services.checkSource(m.id);
    } on SourceException catch (e) {
      onError(e);
    }
  }

  Future<void> _remove(BuildContext context) async {
    final l = context.l10n;
    final services = Services.read(context);
    final ok = await showKDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l.settingsRemoveSourceTitle),
        content: Text(
          [
            l.settingsRemoveSourceBody(source.name),
            // BUG-234: only network sources have downloads.
            if (source.type != SourceType.local) l.sourcesRemoveDownloads,
            // A synced source goes from every device of the family.
            if (source.sync != SourceSyncMode.off && services.sync.paired)
              l.sourcesRemoveEverywhere,
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(l.settingsRemove),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await services.deleteSource(source.id);
    } on SourceException catch (e) {
      onError(e);
    }
  }

  Future<void> _speedTest(BuildContext context) => showKDialog<void>(
    context: context,
    builder: (_) => SpeedTestDialog(source: source),
  );
}

/// The chip state with the availability monitor's status (NET-024): a
/// running check or scan wins; "no access" has its own words (UI-053).
_Online _withMonitor(_Online state, TargetAvailability? monitor) {
  if (state == _Online.checking || state == _Online.scanning) return state;
  return switch (monitor?.status) {
    Availability.available || Availability.slow => _Online.online,
    Availability.unavailable => _Online.offline,
    Availability.noAccess => _Online.noAccess,
    Availability.noNetwork => _Online.unknown,
    Availability.unknown || null => state,
  };
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.state);

  final _Online state;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final (text, color) = switch (state) {
      _Online.online => (l.sourcesStatusOnline, KColors.statusOk),
      _Online.offline => (l.sourcesStatusOffline, KColors.statusProblem),
      _Online.noAccess => (l.sourcesStatusNoAccess, KColors.statusProblem),
      _Online.unknown => (l.sourcesStatusUnknown, KColors.textTertiary),
      _Online.checking => (l.sourcesStatusChecking, KColors.textSecondary),
      _Online.scanning => (l.settingsScanning, theme.colorScheme.primary),
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 150),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: color.withValues(alpha: .14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, size: 8, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: KColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Runs a speed test and shows the result in plain words.
class SpeedTestDialog extends StatefulWidget {
  const SpeedTestDialog({super.key, required this.source});

  final ManagedSource source;

  @override
  State<SpeedTestDialog> createState() => _SpeedTestDialogState();
}

class _SpeedTestDialogState extends State<SpeedTestDialog> {
  SpeedResult? _result;
  SourceException? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final services = Services.read(context);
    try {
      final r = await services.speedTest(widget.source.id);
      if (mounted) setState(() => _result = r);
    } on SourceException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final r = _result;
    final e = _error;
    final Widget body;
    if (e != null) {
      body = SourceErrorView(code: e.code, detail: e.detail);
    } else if (r == null) {
      body = Row(
        children: [
          const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(l.sourcesSpeedRunning)),
        ],
      );
    } else {
      final speed = r.bytesPerSec;
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (speed != null)
            Text(
              l.sourcesSpeedRead(formatSpeed(l, speed)),
              style: theme.textTheme.titleMedium,
            ),
          Text(l.sourcesSpeedResponse(l.sourcesLatencyMs(r.latencyMs))),
          const SizedBox(height: 8),
          if (speed == null)
            Text(l.sourcesSpeedNoFile, style: theme.textTheme.bodySmall)
          else ...[
            if (speed < slowFor4kBytesPerSec)
              Text(l.sourcesSpeedSlow, style: theme.textTheme.bodySmall),
            if (r.file != null)
              Text(
                l.sourcesSpeedFile(r.file!),
                style: theme.textTheme.labelSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ],
      );
    }
    return AlertDialog(
      title: Text(l.sourcesSpeedResultTitle(widget.source.name)),
      content: SizedBox(width: 420, child: body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.sourcesClose),
        ),
      ],
    );
  }
}
