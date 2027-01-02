// SPDX-License-Identifier: MPL-2.0
//
// «Состояние» (UI-017, ADR-0125): everything a bug report needs on one
// screen — the diagnostic report in one click (the same zip as Settings →
// Diagnostics and the player's «Сохранить отчёт», CORE-008 / PLAY-010),
// versions of the app, the core and the engines (libmpv, FFmpeg, SQLite),
// the speed test of each source (the core's `speed_test`, NET-011), the
// tail of the log and the crash reports. Nothing leaves the device by
// itself: the user saves the report or copies a crash report and attaches
// it to an issue. One column on a phone; two on a desktop, tablet and TV
// (remote focus on every action, the log scrolls with the arrows).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../errors/friendly_errors.dart';
import '../l10n/l10n.dart';
import '../screens/sources_screen.dart' show SpeedTestDialog;
import '../services/app_services.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/copied.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_window.dart';
import '../widgets/key_scroll.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';
import 'diagnostics.dart';
import 'diagnostics_section.dart' show showDiagnosticsSaved;
import '../widgets/k_overlays.dart';
import '../widgets/format.dart';
import '../widgets/waiting.dart';

/// Log lines the screen shows (the report carries all of them).
const statusLogLines = 300;

/// Opens the screen over the current page.
Future<void> openStatusScreen(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const StatusScreen()));

class StatusScreen extends StatefulWidget {
  const StatusScreen({super.key, this.diagnostics});

  /// Default: [Diagnostics.instance].
  final Diagnostics? diagnostics;

  @override
  State<StatusScreen> createState() => _StatusScreenState();
}

class _StatusScreenState extends State<StatusScreen> {
  Diagnostics get _d => widget.diagnostics ?? Diagnostics.instance;

  List<String> _log = const [];
  List<CrashInfo> _crashes = const [];
  Map<String, String> _engines = const {};
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    _enabled = _d.state.enabled;
    _d.addListener(_changed);
    unawaited(_reload());
    unawaited(
      _d.engineVersions().then((v) {
        if (mounted) setState(() => _engines = v);
      }),
    );
  }

  @override
  void dispose() {
    _d.removeListener(_changed);
    super.dispose();
  }

  /// Opt-in, clear or a new crash: the lists follow.
  void _changed() {
    if (!mounted) return;
    final enabled = _d.state.enabled;
    setState(() => _enabled = enabled);
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final log = await _d.recentLog(maxLines: statusLogLines);
    final crashes = _d.crashes();
    if (!mounted) return;
    _d.refresh();
    setState(() {
      _log = log;
      _crashes = crashes;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Services.of(context),
      builder: (context, _) => SettingsPage(
        key: const ValueKey('status-page'),
        scrollKey: const ValueKey('status-list'),
        icon: Icons.monitor_heart_outlined,
        title: l.statusTitle,
        children: [
          _ExportCard(diagnostics: _d),
          _LogSection(
            diagnostics: _d,
            enabled: _enabled,
            lines: _log.length,
            onOpen: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => LogScreen(diagnostics: _d),
              ),
            ),
          ),
          _CrashSection(diagnostics: _d, enabled: _enabled, crashes: _crashes),
          _VersionsSection(engines: _engines),
          const _SpeedSection(),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------- export

/// Types and the last measured speed of the sources, without names,
/// addresses or user names: what the report carries about them.
String statusSourcesSummary(List<ManagedSource> sources) => [
  for (final s in sources)
    [
      s.type.name,
      if (!s.enabled) 'disabled',
      switch (s.status.online) {
        true => 'online',
        false => 'offline',
        null => 'unchecked',
      },
      if (s.status.speedBytesPerSec != null) '${s.status.speedBytesPerSec} B/s',
      if (s.status.latencyMs != null) '${s.status.latencyMs} ms',
      if (s.status.speedMeasuredAt != null)
        s.status.speedMeasuredAt!.toUtc().toIso8601String(),
    ].join(' · '),
].join('\n');

/// Writes the diagnostic report (with the sources' summary) and shows the
/// "Report saved" dialog with the prefilled issue.
Future<void> exportStatusReport(BuildContext context, Diagnostics d) async {
  final services = Services.read(context);
  final l = context.l10n;
  final sources = statusSourcesSummary(services.managedSources);
  DiagnosticsExport? report;
  try {
    report = await d.exportReport(
      build: services.buildInfo,
      preferences: services.preferences,
      attachments: {if (sources.isNotEmpty) 'sources.txt': sources},
    );
  } catch (e) {
    if (context.mounted) {
      _say(context, l.settingsDiagnosticsFailed(errorTextOf(l, e)));
    }
    return;
  }
  if (report == null || !context.mounted) return;
  await showDiagnosticsSaved(context, report);
}

class _ExportCard extends StatelessWidget {
  const _ExportCard({required this.diagnostics});

  final Diagnostics diagnostics;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final busy = diagnostics.busy;
    final can = diagnostics.available;
    return Padding(
      key: const ValueKey('status-export'),
      // On a TV in line with the headings below: the ring of the button was
      // cut by the edge of the list (BUG-698).
      padding: EdgeInsets.only(left: d.isTv ? 12 : 0, bottom: d.isTv ? 22 : 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            can ? l.statusExportBody : l.statusUnavailable,
            style: settingsLeadStyle(context),
          ),
          const SizedBox(height: 16),
          KButton(
            key: const ValueKey('status-export-button'),
            label: busy ? l.settingsDiagnosticsExporting : l.statusExportButton,
            icon: Icons.download_rounded,
            primary: true,
            lens: true,
            autofocus: d.isTv,
            onPressed: !can || busy
                ? null
                : () => exportStatusReport(context, diagnostics),
          ),
          if (can && !diagnostics.state.enabled) ...[
            const SizedBox(height: 10),
            Text(
              l.settingsDiagnosticsExportOff,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

// --------------------------------------------------------------- versions

/// Rows of the versions section: label → value.
List<(String, String, String)> statusVersionRows(
  AppLocalizations l,
  AppServices services,
  Map<String, String> engines,
) {
  final b = services.buildInfo;
  return [
    // The full one is in the report: a store shows no pre-release.
    ('app', l.statusVersionApp, '${b.shownVersion} (${b.flavor})'),
    (
      'core',
      l.statusVersionCore,
      b.coreVersion == null
          ? l.aboutCoreMissing
          : '${b.coreVersion} (${b.coreFlavor ?? b.flavor})',
    ),
    ('mpv', l.statusVersionMpv, engines['mpv'] ?? l.statusVersionUnknown),
    (
      'ffmpeg',
      l.statusVersionFfmpeg,
      engines['ffmpeg'] ?? l.statusVersionUnknown,
    ),
    (
      'sqlite',
      l.statusVersionSqlite,
      engines['sqlite'] ?? l.statusVersionUnknown,
    ),
    ('platform', l.statusVersionPlatform, currentOsVersion()),
  ];
}

class _VersionsSection extends StatelessWidget {
  const _VersionsSection({required this.engines});

  final Map<String, String> engines;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final rows = statusVersionRows(l, Services.of(context), engines);
    return SettingsSection(
      key: const ValueKey('status-versions'),
      icon: Icons.memory_rounded,
      title: l.statusVersionsTitle,
      children: [
        for (final (id, label, value) in rows)
          SettingsTile(
            key: ValueKey('status-version-$id'),
            icon: Icons.memory_rounded,
            title: label,
            value: value,
          ),
        SettingsTile(
          key: const ValueKey('status-versions-copy'),
          icon: Icons.copy_rounded,
          title: l.statusVersionsCopy,
          sign: Icons.copy_rounded,
          onTap: () async {
            await Clipboard.setData(
              ClipboardData(
                text: [for (final (_, k, v) in rows) '$k: $v'].join('\n'),
              ),
            );
            if (context.mounted) _say(context, l.statusCopied);
          },
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ speed

class _SpeedSection extends StatelessWidget {
  const _SpeedSection();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final canTest = services.sourceManager.canSpeedTest;
    final sources = services.shownManagedSources;
    return SettingsSection(
      key: const ValueKey('status-speed'),
      icon: Icons.speed_rounded,
      title: l.statusSpeedTitle,
      subtitle: canTest ? l.statusSpeedSubtitle : l.statusSpeedUnavailable,
      children: [
        if (sources.isEmpty) SettingsNote(l.statusSpeedNoSources),
        for (final s in sources)
          SettingsTile(
            key: ValueKey('status-speed-${s.id}'),
            icon: Icons.storage_rounded,
            title: l.placeName(s.name),
            subtitle: _last(l, s),
            subtitleLines: 2,
            onTap: canTest && s.enabled
                ? () => showKDialog<void>(
                    context: context,
                    builder: (_) => SpeedTestDialog(source: s),
                  )
                : null,
            sign: Icons.speed_rounded,
          ),
      ],
    );
  }

  String _last(AppLocalizations l, ManagedSource s) {
    final type = sourceTypeLabel(l, s.type);
    final speed = s.status.speedBytesPerSec;
    final latency = s.status.latencyMs;
    final at = s.status.speedMeasuredAt;
    if (latency == null || at == null) return '$type · ${l.statusSpeedNever}';
    return [
      type,
      if (speed != null) formatSpeed(l, speed),
      l.sourcesSpeedResponse(l.sourcesLatencyMs(latency)),
      formatAgo(l, at),
    ].join(' · ');
  }
}

// ---------------------------------------------------------------- crashes

class _CrashSection extends StatelessWidget {
  const _CrashSection({
    required this.diagnostics,
    required this.enabled,
    required this.crashes,
  });

  final Diagnostics diagnostics;
  final bool enabled;
  final List<CrashInfo> crashes;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    String when(DateTime? t) => t == null
        ? ''
        : '${DateFormat.yMMMd(locale).format(t.toLocal())}, '
              '${clockTime(locale, t.toLocal())}';
    return SettingsSection(
      key: const ValueKey('status-crashes'),
      icon: Icons.report_problem_outlined,
      title: l.statusCrashTitle,
      subtitle: l.statusCrashSubtitle,
      children: [
        if (!enabled)
          SettingsNote(l.statusCrashOff)
        else if (crashes.isEmpty)
          SettingsNote(
            l.statusCrashNone,
            key: const ValueKey('status-crashes-none'),
          ),
        for (final c in crashes)
          SettingsTile(
            key: ValueKey('status-crash-${c.name}'),
            icon: Icons.bug_report_outlined,
            title: c.headline.isEmpty ? c.kind : c.headline,
            subtitle: [
              when(c.time),
              c.kind,
            ].where((s) => s.isNotEmpty).join(' · '),
            onTap: () => _open(context, c),
          ),
      ],
    );
  }

  Future<void> _open(BuildContext context, CrashInfo c) async {
    final l = context.l10n;
    final text = diagnostics.crashText(c.name);
    if (text == null) {
      _say(context, l.statusCrashGone);
      return;
    }
    await showKDialog<void>(
      context: context,
      builder: (dialog) {
        final theme = Theme.of(dialog);
        return Copied(
          text: text,
          said: l.statusCopied,
          builder: (context, copy, copied) => KWindow(
            key: const ValueKey('status-crash-dialog'),
            maxWidth: 680,
            title: c.headline.isEmpty ? c.kind : c.headline,
            message: l.statusCrashSendHint,
            actions: [
              KButton(
                label: l.settingsDiagnosticsClose,
                onPressed: () => Navigator.of(dialog).pop(),
              ),
              KButton(
                key: const ValueKey('status-crash-copy'),
                label: copied ? l.statusCopied : l.statusCopy,
                onPressed: copy,
              ),
              KButton(
                key: const ValueKey('status-crash-report'),
                label: l.statusExportButton,
                primary: true,
                autofocus: true,
                onPressed: () {
                  Navigator.of(dialog).pop();
                  unawaited(exportStatusReport(context, diagnostics));
                },
              ),
            ],
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(dialog).height * .4,
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// -------------------------------------------------------------------- log

/// `ERROR` / `WARN` lines of the log (the format `pa-log` writes).
bool statusIsError(String line) =>
    line.contains(' ERROR ') || line.contains(' WARN ');

/// Whether the log is kept, and the way to it.
class _LogSection extends StatelessWidget {
  const _LogSection({
    required this.diagnostics,
    required this.enabled,
    required this.lines,
    required this.onOpen,
  });

  final Diagnostics diagnostics;
  final bool enabled;
  final int lines;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('status-log'),
      icon: Icons.receipt_long_outlined,
      title: l.statusLogTitle,
      children: [
        if (diagnostics.available)
          SettingsSwitchTile(
            key: const ValueKey('status-log-keep'),
            icon: Icons.save_outlined,
            title: l.settingsDiagnosticsKeep,
            subtitle: l.settingsDiagnosticsKeepSubtitle,
            value: enabled,
            onChanged: (on) async {
              try {
                await diagnostics.setEnabled(on);
              } catch (e) {
                if (context.mounted) {
                  _say(context, l.settingsDiagnosticsFailed(errorTextOf(l, e)));
                }
              }
            },
          ),
        if (enabled)
          SettingsTile(
            key: const ValueKey('status-log-open'),
            icon: Icons.receipt_long_outlined,
            title: l.statusLogOpen,
            value: lines == 0 ? l.statusLogEmpty : l.statusLogLines(lines),
            onTap: onOpen,
          ),
        if (enabled && diagnostics.state.hasData)
          SettingsTile(
            key: const ValueKey('status-log-clear'),
            icon: Icons.delete_sweep_outlined,
            title: l.settingsDiagnosticsClear,
            trailing: const SizedBox.shrink(),
            onTap: () async {
              await diagnostics.clear();
              if (context.mounted) _say(context, l.settingsDiagnosticsCleared);
            },
          ),
      ],
    );
  }
}

/// The log on a page of its own, as wide as the window (DSN-054): newest at
/// the bottom, opened there.
class LogScreen extends StatefulWidget {
  const LogScreen({super.key, required this.diagnostics});

  final Diagnostics diagnostics;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  List<String>? _lines;
  bool _errorsOnly = false;
  final _filters = FocusNode(
    debugLabel: 'log-filters',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The remote sees where it is: on the chosen filter.
      if (!mounted || !KDensity.of(context).isTv) return;
      _filters.traversalDescendants.firstOrNull?.requestFocus();
    });
  }

  @override
  void dispose() {
    _filters.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final lines = await widget.diagnostics.recentLog(maxLines: statusLogLines);
    if (mounted) setState(() => _lines = lines);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final lines = _lines;
    final shown = _errorsOnly ? lines?.where(statusIsError).toList() : lines;
    return Scaffold(
      key: const ValueKey('status-log-page'),
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            d.pageInsets.top + (d.isTv ? 12 : 0),
            d.pageInsets.right,
            16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (!d.isTv) ...[
                    IconButton(
                      tooltip: l.commonBack,
                      onPressed: () => Navigator.of(context).maybePop(),
                      color: KColors.textPrimary,
                      icon: const BackButtonIcon(),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(l.statusLogTitle, style: theme.headlineLarge),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Focus(
                focusNode: _filters,
                child: FocusTraversalGroup(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterPill(
                        key: const ValueKey('status-log-all'),
                        label: l.statusLogAll,
                        selected: !_errorsOnly,
                        onTap: () => setState(() => _errorsOnly = false),
                      ),
                      FilterPill(
                        key: const ValueKey('status-log-errors'),
                        label: l.statusLogErrorsOnly,
                        selected: _errorsOnly,
                        onTap: () => setState(() => _errorsOnly = true),
                      ),
                      FilterPill(
                        key: const ValueKey('status-log-refresh'),
                        label: l.statusLogRefresh,
                        icon: Icons.refresh_rounded,
                        selected: false,
                        onTap: _reload,
                      ),
                      if (shown != null && shown.isNotEmpty)
                        FilterPill(
                          key: const ValueKey('status-log-copy'),
                          label: l.statusCopy,
                          icon: Icons.copy_rounded,
                          selected: false,
                          onTap: () async {
                            await Clipboard.setData(
                              ClipboardData(text: shown.join('\n')),
                            );
                            if (context.mounted) _say(context, l.statusCopied);
                          },
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: shown == null
                    ? WaitingPage(
                        label: l.commonLoading,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 8,
                          children: [
                            for (var i = 0; i < 40; i++)
                              WaitingLine(
                                width: 180.0 + i * 7 % 5 * 60,
                                style: theme.bodySmall,
                              ),
                          ],
                        ),
                      )
                    : shown.isEmpty
                    ? Text(
                        l.statusLogEmpty,
                        key: const ValueKey('status-log-empty'),
                        style: theme.bodyLarge?.copyWith(
                          color: KColors.textSecondary,
                        ),
                      )
                    : LogView(lines: shown),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The lines of the log, newest at the bottom, scrolled there on open; with
/// focus (TV remote, keyboard) the arrows scroll it and leave it at its ends.
class LogView extends StatefulWidget {
  const LogView({super.key, required this.lines});

  final List<String> lines;

  @override
  State<LogView> createState() => _LogViewState();
}

class _LogViewState extends State<LogView> {
  final _scroll = ScrollController();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
  }

  @override
  void didUpdateWidget(LogView old) {
    super.didUpdateWidget(old);
    if (old.lines.length != widget.lines.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
    }
  }

  void _toEnd() {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
      height: 1.5,
    );
    return Semantics(
      label: context.l10n.statusLogTitle,
      child: KeyScroll(
        controller: _scroll,
        onFocusChange: (f) => setState(() => _focused = f),
        child: AnimatedContainer(
          key: const ValueKey('status-log-view'),
          duration: KMotion.focus,
          decoration: BoxDecoration(
            color: KColors.overlay(.04),
            borderRadius: BorderRadius.circular(d.panelRadius * .75),
            border: Border.all(
              color: _focused && KFocusLook.of(context)
                  ? KColors.focusFill
                  : KColors.overlay(.06),
              width: 1.5,
            ),
          ),
          child: Scrollbar(
            controller: _scroll,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.all(16),
              child: SelectionArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final line in widget.lines)
                      Text(
                        line,
                        style: style?.copyWith(
                          color: line.contains(' ERROR ')
                              ? KColors.statusProblem
                              : line.contains(' WARN ')
                              ? KColors.statusWarning
                              : KColors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));
