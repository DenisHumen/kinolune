// SPDX-License-Identifier: MPL-2.0
//
// «Всё ли в порядке» (UI-044): four lines a person understands — sources,
// storage space, sync and updates — each green, yellow or red (with an
// icon and a word, not only a colour) and, when something is wrong, one
// «Исправить» that opens the place where it is fixed (a NAS that does not
// let us in → its sign-in form). Codes and logs stay on «Состояние»
// (UI-017), one row below. Reads what the app already knows: the sources'
// checks, the offline folder's free space, the folder sync state and the
// update controller; nothing is sent anywhere. Opened from the basic
// section «Обновления и о программе» of Settings (UI-041), visible without
// the advanced switch.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMoonRing, PaMotion, PaSpectralEdge;

import '../errors/error_view.dart';
import '../errors/friendly_errors.dart';
import '../features/updates/update_controller.dart';
import '../features/updates/update_section.dart' show updateProblemText;
import '../l10n/l10n.dart';
import '../offline/offline_downloads.dart';
import '../offline/offline_ui.dart' show formatOfflineSize;
import '../services/app_services.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../sync/device_sync.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/whole_words.dart';
import 'status_screen.dart' show openStatusScreen;

/// Green, yellow, red; [off] is grey: not set up or not on this device.
enum HealthLevel { ok, warning, problem, off }

/// One line of the screen.
@immutable
class HealthItem {
  const HealthItem({
    required this.id,
    required this.level,
    required this.status,
    this.text,
    this.fix,
    this.fixLabel,
    this.source,
  });

  /// `sources`, `storage`, `sync`, `updates`.
  final String id;
  final HealthLevel level;

  /// Short: «Все 3 на связи», «Свободно 48 ГБ».
  final String status;

  /// What is wrong and what to do; null when all is well.
  final String? text;

  /// The action of «Исправить»; null: no button.
  final ErrorFix? fix;

  /// Overrides the button's label («Настроить», «Обновить»).
  final String? fixLabel;

  /// The source [fix] is about.
  final ManagedSource? source;
}

/// The worst level of [items]; grey lines do not count.
HealthLevel overallHealth(Iterable<HealthItem> items) {
  var worst = HealthLevel.ok;
  for (final i in items) {
    if (i.level == HealthLevel.problem) return HealthLevel.problem;
    if (i.level == HealthLevel.warning) worst = HealthLevel.warning;
  }
  return worst;
}

/// Sources: red when one does not open (its error and action), yellow when
/// none is added or some are not checked yet.
HealthItem sourcesHealth(AppLocalizations l, List<ManagedSource> all) {
  final sources = all.where((s) => s.enabled).toList();
  if (sources.isEmpty) {
    return HealthItem(
      id: 'sources', // l10n-ignore
      level: HealthLevel.warning,
      status: l.healthSourcesNone,
      text: l.healthSourcesNoneText,
      fix: ErrorFix.openSources,
      fixLabel: l.healthAddSource,
    );
  }
  final failing = [
    for (final s in sources)
      if (s.status.currentError != null || s.status.online == false) s,
  ];
  if (failing.isNotEmpty) {
    final first = failing.first;
    final error = first.status.currentError;
    final code = error == null
        ? SourceErrorCode.unreachable
        : classifySourceMessage(error);
    return HealthItem(
      id: 'sources', // l10n-ignore
      level: HealthLevel.problem,
      status: l.healthSourcesFailing(failing.length, sources.length),
      text: l.healthSourceError(
        sourceSpokenName(l, first.name, first.type),
        sourceErrorText(l, code),
      ),
      fix: sourceErrorFix(code),
      source: first,
    );
  }
  if (sources.any((s) => s.status.online == null)) {
    return HealthItem(
      id: 'sources', // l10n-ignore
      level: HealthLevel.warning,
      status: l.healthSourcesUnchecked,
      fix: ErrorFix.retry,
      fixLabel: l.healthCheckNow,
    );
  }
  return HealthItem(
    id: 'sources', // l10n-ignore
    level: HealthLevel.ok,
    status: l.healthSourcesOk(sources.length),
  );
}

/// Less than this is red: downloads and the library database stop.
const healthCriticalFreeBytes = 500 * 1000 * 1000;

/// Storage space of the download folder's volume: yellow below 2 GiB or
/// what downloads keep free (5 %, at most 10 GB, as on Downloads), red
/// below 500 MB or a fifth of that.
HealthItem storageHealth(
  AppLocalizations l,
  Locale locale,
  OfflineSettings? settings,
) {
  final free = settings?.availableBytes;
  if (free == null) {
    return HealthItem(
      id: 'storage', // l10n-ignore
      level: HealthLevel.off,
      status: l.healthStorageUnknown,
    );
  }
  final size = formatOfflineSize(l, locale, free);
  final kept = settings?.reserveBytes ?? 0;
  if (free < healthCriticalFreeBytes || free * 5 < kept) {
    return HealthItem(
      id: 'storage', // l10n-ignore
      level: HealthLevel.problem,
      status: l.healthStorageFree(size),
      text: l.healthStorageCritical,
      fix: ErrorFix.freeSpace,
    );
  }
  if (free < (2 << 30) || free < kept) {
    return HealthItem(
      id: 'storage', // l10n-ignore
      level: HealthLevel.warning,
      status: l.healthStorageFree(size),
      text: l.healthStorageLow,
      fix: ErrorFix.freeSpace,
    );
  }
  return HealthItem(
    id: 'storage', // l10n-ignore
    level: HealthLevel.ok,
    status: l.healthStorageFree(size),
  );
}

/// A folder sync older than this is yellow.
const healthSyncStale = Duration(days: 2);

/// Sync of the family: red when the last round failed, yellow when it has
/// not reached the folder for two days, grey when it is off.
HealthItem syncHealth(
  AppLocalizations l, {
  required bool available,
  required bool paired,
  required FolderSyncState? folder,
  required DateTime now,
}) {
  if (!available) {
    return HealthItem(
      id: 'sync', // l10n-ignore
      level: HealthLevel.off,
      status: l.healthSyncUnavailable,
    );
  }
  final f = folder;
  if (f != null && f.enabled) {
    final error = f.error;
    // UI-064: not a failure — this device only has to join the family.
    if (error == FolderSyncError.unpaired) {
      // Nobody asked for a folder: one device of its own is in order.
      if (f.mode == FolderSyncMode.auto) {
        return HealthItem(
          id: 'sync', // l10n-ignore
          level: HealthLevel.off,
          status: l.healthSyncAlone,
        );
      }
      return HealthItem(
        id: 'sync', // l10n-ignore
        level: HealthLevel.warning,
        status: l.ui064FolderUnpaired,
        text: l.ui064FolderUnpairedHint,
        fix: ErrorFix.openSync,
        fixLabel: l.ui064FolderPair,
      );
    }
    if (error != null) {
      return HealthItem(
        id: 'sync', // l10n-ignore
        level: HealthLevel.problem,
        status: l.healthSyncFailed,
        text: switch (error) {
          FolderSyncError.unavailable => l.devicesFolderErrorUnavailable,
          FolderSyncError.denied => l.devicesFolderErrorDenied,
          FolderSyncError.full => l.devicesFolderErrorFull,
          FolderSyncError.unpaired => l.ui064FolderUnpaired,
          FolderSyncError.other => l.devicesFolderErrorOther,
        },
        fix: ErrorFix.openSync,
      );
    }
    final last = f.lastSync;
    if (last == null || now.difference(last) > healthSyncStale) {
      return HealthItem(
        id: 'sync', // l10n-ignore
        level: HealthLevel.warning,
        status: last == null
            ? l.healthSyncNever
            : l.healthSyncLast(formatAgo(l, last, now: now)),
        text: l.healthSyncStale,
        fix: ErrorFix.openSync,
      );
    }
    return HealthItem(
      id: 'sync', // l10n-ignore
      level: HealthLevel.ok,
      status: l.healthSyncLast(formatAgo(l, last, now: now)),
    );
  }
  if (paired) {
    return HealthItem(
      id: 'sync', // l10n-ignore
      level: HealthLevel.ok,
      status: l.healthSyncPaired,
    );
  }
  // SYNC-015: the folder picks itself once a writable network source
  // exists; until then sync waits, nothing to fix.
  if (f != null && f.mode == FolderSyncMode.auto) {
    return HealthItem(
      id: 'sync', // l10n-ignore
      level: HealthLevel.off,
      status: l.healthSyncAuto,
    );
  }
  return HealthItem(
    id: 'sync', // l10n-ignore
    level: HealthLevel.off,
    status: l.healthSyncOff,
    fix: ErrorFix.openSync,
    fixLabel: l.healthSetUp,
  );
}

/// Updates: yellow when a new version waits or the last step failed, grey
/// for store builds (the store updates them) and before the first check.
HealthItem updatesHealth(
  AppLocalizations l,
  UpdateController? c, {
  required String Function() problemText,
}) {
  if (c == null) {
    return HealthItem(
      id: 'updates', // l10n-ignore
      level: HealthLevel.off,
      status: l.healthUpdatesStore,
    );
  }
  final version = c.release?.version.text ?? '';
  switch (c.phase) {
    case UpdatePhase.failed:
      return HealthItem(
        id: 'updates', // l10n-ignore
        level: HealthLevel.warning,
        status: l.healthUpdatesFailed,
        text: problemText(),
        fix: ErrorFix.openUpdates,
      );
    case UpdatePhase.available ||
        UpdatePhase.downloading ||
        UpdatePhase.verifying ||
        UpdatePhase.installing ||
        UpdatePhase.readyToInstall ||
        UpdatePhase.restartNeeded ||
        UpdatePhase.handedOver:
      return HealthItem(
        id: 'updates', // l10n-ignore
        level: HealthLevel.warning,
        status: l.healthUpdatesAvailable(version),
        fix: ErrorFix.openUpdates,
        fixLabel: l.healthUpdate,
      );
    case UpdatePhase.installed:
    case UpdatePhase.upToDate:
      return HealthItem(
        id: 'updates', // l10n-ignore
        level: HealthLevel.ok,
        status: l.healthUpdatesOk(c.current.text),
      );
    case UpdatePhase.idle || UpdatePhase.checking:
      if (c.lastCheck == null) {
        return HealthItem(
          id: 'updates', // l10n-ignore
          level: HealthLevel.off,
          status: l.healthUpdatesNever,
          fix: ErrorFix.openUpdates,
          fixLabel: l.healthCheckNow,
        );
      }
      return HealthItem(
        id: 'updates', // l10n-ignore
        level: HealthLevel.ok,
        status: l.healthUpdatesOk(c.current.text),
      );
  }
}

/// Opens the screen over the current page.
Future<void> openHealthScreen(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const HealthScreen()));

class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key, this.checkOnOpen = true});

  /// Check the sources and read the sync state when the screen opens.
  final bool checkOnOpen;

  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends State<HealthScreen> {
  FolderSyncState? _folder;
  bool _checking = false;

  /// How many lines have settled after a check: they do it one after
  /// another, from the top.
  int _settled = _lines;
  Timer? _settle;
  static const _lines = 4;

  /// A node for the button of each area: handed on from one button to the
  /// next, a node in focus would leave the new one unlit.
  final _fixNodes = <String, FocusNode>{};
  FocusNode _fixNode(String area) => _fixNodes.putIfAbsent(
    area,
    () => FocusNode(debugLabel: 'health-fix-$area'),
  );
  final _checkNode = FocusNode(debugLabel: 'health-check');

  @override
  void dispose() {
    _settle?.cancel();
    for (final n in _fixNodes.values) {
      n.dispose();
    }
    _checkNode.dispose();
    super.dispose();
  }

  void _settleLines() {
    _settle?.cancel();
    if (PaMotion.of(context).reduceMotion) {
      setState(() => _settled = _lines);
      return;
    }
    _settle = Timer.periodic(const Duration(milliseconds: 140), (t) {
      if (!mounted) return t.cancel();
      setState(() => _settled++);
      if (_settled >= _lines) t.cancel();
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.checkOnOpen) {
        unawaited(_check());
      } else {
        unawaited(_readSync());
      }
    });
  }

  Future<void> _readSync() async {
    if (!mounted) return;
    final sync = Services.read(context).sync;
    if (!sync.available) return;
    try {
      final f = await sync.folderSync();
      if (mounted) setState(() => _folder = f);
    } on Object {
      // The card shows sync as not set up.
    }
  }

  /// Checks every source, re-reads the free space and the sync state.
  Future<void> _check() async {
    if (!mounted || _checking) return;
    final services = Services.read(context);
    _settle?.cancel();
    setState(() {
      _checking = true;
      _settled = 0;
    });
    try {
      await services.refreshSources();
      await Future.wait([
        for (final s in services.managedSources)
          if (s.enabled)
            services.checkSource(s.id).then<void>((_) {}, onError: (_) {}),
        if (services.offline != null)
          services.offline!.refresh().then<void>((_) {}, onError: (_) {}),
        _readSync(),
      ]);
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        _settleLines();
        _aim();
      }
    }
  }

  List<HealthItem> _items(BuildContext context, AppServices services) {
    final l = context.l10n;
    return [
      sourcesHealth(l, services.shownManagedSources),
      storageHealth(
        l,
        Localizations.localeOf(context),
        services.offline?.settings,
      ),
      syncHealth(
        l,
        available: services.sync.available,
        paired: services.sync.available && services.sync.paired,
        folder: _folder,
        now: services.clock(),
      ),
      updatesHealth(
        l,
        services.updates,
        problemText: () => updateProblemText(context, services.updates!),
      ),
    ];
  }

  /// On a TV the remote waits at the button for what was found, unless it
  /// was moved on.
  void _aim() {
    if (!KDensity.of(context).isTv) return;
    final before = FocusScope.of(context).focusedChild;
    if (before != null && before != _checkNode) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.isCurrentOf(context) ?? true)) return;
      final fix = _fixNodes.values
          .where((n) => n.context?.mounted ?? false)
          .firstOrNull;
      (fix ?? _checkNode).requestFocus();
    });
  }

  /// What [HealthItem.fix] does.
  void _fix(HealthItem i) =>
      unawaited(runErrorFix(context, i.fix!, source: i.source, retry: _check));

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        services,
        ?services.offline,
        ?services.updates,
      ]),
      builder: (context, _) {
        final items = _items(context, services);
        final level = overallHealth(items);
        // The one thing to do first; the others wait in their lines.
        final first = level == HealthLevel.ok
            ? null
            : items.where((i) => i.level == level && i.fix != null).firstOrNull;
        final result = _Result(
          level: level,
          first: first,
          checking: _checking,
          onCheck: _check,
          fixNode: first == null ? null : _fixNode(first.id),
          checkNode: _checkNode,
          onFix: first == null ? null : () => _fix(first),
        );
        final wide =
            KDensity.of(context).isTv ||
            MediaQuery.sizeOf(context).width >= SettingsPage.besideFrom + 80;
        return SettingsPage(
          key: const ValueKey('health-page'),
          scrollKey: const ValueKey('health-list'),
          title: l.healthTitle,
          beside: wide ? result : null,
          // The remote starts at what is to be done, in the result.
          focusFirst: false,
          children: [
            if (!wide) ...[result, const SizedBox(height: 28)],
            SettingsRows(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (n, i) in items.indexed)
                    _HealthLine(
                      item: i,
                      waiting: _checking || n >= _settled,
                      onFix: i.fix == null || identical(i, first)
                          ? null
                          : () => _fix(i),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            SettingsRows(
              child: SettingsTile(
                key: const ValueKey('health-details'),
                icon: Icons.monitor_heart_outlined,
                title: l.healthDetails,
                subtitle: l.healthDetailsSubtitle,
                onTap: () => openStatusScreen(context),
              ),
            ),
          ],
        );
      },
    );
  }
}

(IconData, Color, String) _look(AppLocalizations l, HealthLevel level) =>
    switch (level) {
      HealthLevel.ok => (
        Icons.check_rounded,
        KColors.statusOk,
        l.healthLevelOk,
      ),
      HealthLevel.warning => (
        Icons.priority_high_rounded,
        KColors.statusWarning,
        l.healthLevelWarning,
      ),
      HealthLevel.problem => (
        Icons.close_rounded,
        KColors.statusProblem,
        l.healthLevelProblem,
      ),
      HealthLevel.off => (
        Icons.remove_rounded,
        KColors.textTertiary,
        l.healthLevelOff,
      ),
    };

String _areaOf(AppLocalizations l, HealthItem i) => switch (i.id) {
  'sources' => l.healthAreaSources, // l10n-ignore
  'storage' => l.healthAreaStorage, // l10n-ignore
  'sync' => l.healthAreaSync, // l10n-ignore
  _ => l.healthAreaUpdates,
};

/// The answer to «Is everything fine?»: a sign on dark glass (the ring turns
/// round it while the check runs), one large sentence, what is wrong first
/// and the one white button for it. «Check again» is quiet beside it.
class _Result extends StatelessWidget {
  const _Result({
    required this.level,
    required this.first,
    required this.checking,
    required this.onCheck,
    required this.onFix,
    required this.fixNode,
    required this.checkNode,
  });

  final FocusNode? fixNode;
  final FocusNode checkNode;
  final HealthLevel level;
  final HealthItem? first;
  final bool checking;
  final Future<void> Function() onCheck;
  final VoidCallback? onFix;

  /// The ring is the check that runs; after it the one ring of the page is
  /// at the button.
  static Widget _disc(bool checking, Widget child) => checking
      ? PaMoonRing(busy: true, child: child)
      : PaSpectralEdge(radius: 99, light: PaEdgeLight.quiet, child: child);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
    final (icon, color, _) = _look(l, level);
    final title = switch (level) {
      HealthLevel.ok || HealthLevel.off => l.healthSummaryOk,
      HealthLevel.warning => l.healthSummaryWarning,
      HealthLevel.problem => l.healthSummaryProblem,
    };
    final item = first;
    final fix = item?.fix;
    return Column(
      key: ValueKey('health-summary-${level.name}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(height: d.isPhone || d.isTv ? 4 : 12),
        SizedBox.square(
          dimension: d.isTv ? 72 : 88,
          child: _disc(
            checking,
            DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: KColors.lens,
              ),
              child: Center(
                child: Icon(icon, size: d.isTv ? 32 : 38, color: color),
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Semantics(
          liveRegion: true,
          child: WholeWords(
            title,
            style: d.isTv ? theme.headlineLarge : theme.displayMedium,
          ),
        ),
        if (item != null) ...[
          const SizedBox(height: 8),
          Text(
            item.text ?? '${_areaOf(l, item)}: ${item.status}',
            key: const ValueKey('health-first'),
            style: settingsLeadStyle(context),
          ),
        ],
        const SizedBox(height: 20),
        FocusTraversalGroup(
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (item != null && fix != null)
                Tooltip(
                  message: errorFixHint(l, fix),
                  child: KButton(
                    key: ValueKey('health-${item.id}-fix'),
                    label: item.fixLabel ?? errorFixLabel(l, fix),
                    icon: fix == ErrorFix.retry
                        ? Icons.refresh_rounded
                        : Icons.build_outlined,
                    primary: true,
                    lens: true,
                    focusNode: fixNode,
                    autofocus: d.isTv,
                    onPressed: onFix,
                  ),
                ),
              KButton(
                key: const ValueKey('health-check'),
                label: checking ? l.healthChecking : l.healthCheckAgain,
                icon: Icons.refresh_rounded,
                tall: item != null && fix != null,
                focusNode: checkNode,
                autofocus: d.isTv && fix == null,
                onPressed: checking ? null : () => unawaited(onCheck()),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One area in one line: its state as a sign and a word, what is wrong under
/// the name; a line that can be put right opens the place where it is done.
class _HealthLine extends StatelessWidget {
  const _HealthLine({
    required this.item,
    required this.waiting,
    required this.onFix,
  });

  final HealthItem item;

  /// The check has not come to this line yet.
  final bool waiting;
  final VoidCallback? onFix;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (icon, color, word) = _look(l, item.level);
    return KeyedSubtree(
      key: ValueKey('health-${item.id}'),
      child: SettingsTile(
        key: onFix == null ? null : ValueKey('health-${item.id}-fix'),
        icon: icon,
        leading: SizedBox.square(
          dimension: 24,
          child: AnimatedSwitcher(
            duration: PaMotion.of(context).normal,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: ScaleTransition(
                scale: Tween<double>(begin: .6, end: 1).animate(a),
                child: child,
              ),
            ),
            child: waiting
                ? const PaMoonRing(
                    key: ValueKey('waiting'),
                    busy: true,
                    scale: .5,
                    inset: 2,
                  )
                : Semantics(
                    key: ValueKey('health-${item.id}-${item.level.name}'),
                    label: word,
                    child: Icon(icon, color: color, size: 22),
                  ),
          ),
        ),
        title: _areaOf(l, item),
        value: item.status,
        subtitle: onFix == null ? null : item.text,
        subtitleLines: 3,
        onTap: onFix,
      ),
    );
  }
}
