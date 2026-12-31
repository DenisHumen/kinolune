// SPDX-License-Identifier: MPL-2.0
//
// «Kinolune OS» in «Настройки → Сервер → <сервер>» (DIST-035): updates of
// the operating system of a NAS that runs on it, over the server's
// `GET/POST/PUT /api/v1/system/update`. What runs and what waits, install
// now or in the maintenance window, go back to the previous version, what
// happens by itself and the channel. A server on another system has no such
// section at all.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../l10n/l10n.dart';
import '../os_update/os_update_error.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/calm_error.dart';
import '../widgets/focusable.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/thing_row.dart';
import 'server_setup_screen.dart';
import '../widgets/format.dart';

/// How often the section asks while something goes on.
const kOsUpdatePoll = Duration(seconds: 3);

/// The time a machine needs to restart into another system; a server that
/// does not answer longer is an error.
const kOsRestartPatience = Duration(minutes: 10);

class ServerOsSection extends StatefulWidget {
  const ServerOsSection({super.key, required this.session, this.revision = 0});

  final ServerSession session;

  /// Bumped by the screen when the server says something changed.
  final int revision;

  @override
  State<ServerOsSection> createState() => _ServerOsSectionState();
}

class _ServerOsSectionState extends State<ServerOsSection> {
  ServerOsUpdate? _os;
  bool _busy = false;
  String? _error;
  Timer? _poll;

  /// Since when the machine restarts because of us, and what it ran then.
  DateTime? _restarting;
  String? _before;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ServerOsSection old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      _os = null;
      _error = null;
      _restarting = null;
      unawaited(_load());
    } else if (old.revision != widget.revision) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final session = widget.session;
    try {
      final os = await session.osUpdate();
      if (!mounted || session != widget.session) return;
      setState(() => _take(os));
    } catch (e) {
      if (!mounted || session != widget.session) return;
      setState(() {
        if (_patient) return;
        _restarting = null;
        // A server that never showed this section does not start with an
        // error of it: the screen itself says the server is away.
        if (_os != null) _error = serverErrorText(context.l10n, e);
      });
    }
    _schedule();
  }

  /// The machine may still be on its way to the other system.
  bool get _patient =>
      _restarting != null &&
      DateTime.now().difference(_restarting!) < kOsRestartPatience;

  void _take(ServerOsUpdate? os) {
    // The server is up before the update agent of the system: not yet.
    if (os == null && _patient) return;
    _os = os;
    _error = null;
    if (!_patient ||
        os == null ||
        os.operation == null &&
            (os.version != _before ||
                // The old system with an error: the agent gave up.
                os.error != null)) {
      _restarting = null;
    }
  }

  void _schedule() {
    _poll?.cancel();
    if (_restarting == null && _os?.operation == null) return;
    _poll = Timer(kOsUpdatePoll, () => unawaited(_load()));
  }

  Future<void> _run(Future<ServerOsUpdate> Function(ServerSession) call) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final os = await call(widget.session);
      if (mounted) setState(() => _take(os));
    } catch (e) {
      if (mounted) {
        setState(() {
          _restarting = null;
          _error = switch (e) {
            ServerAdminException(code: ServerErrorCode.conflict) =>
              context.l10n.serverOsBusy,
            _ => serverErrorText(context.l10n, e),
          };
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      _schedule();
    }
  }

  /// Both restart the machine: asked first, with what it interrupts.
  Future<void> _restart(ServerOsAction action, String title) async {
    final l = context.l10n;
    final watching = _os?.watching ?? 0;
    final ok = await showKDialog<bool>(
      context: context,
      builder: (dialog) => KWindow(
        title: title,
        message: [
          l.serverOsRestartNote,
          if (watching > 0) l.serverOsWatching(watching),
          if (_os?.disksBusy ?? false) l.serverOsDisksBusy,
        ].join(' '),
        actions: [
          KButton(
            autofocus: true,
            label: l.commonCancel,
            onPressed: () => Navigator.pop(dialog, false),
          ),
          KButton(
            key: const ValueKey('server-os-confirm'),
            primary: action != ServerOsAction.rollback,
            destructive: action == ServerOsAction.rollback,
            label: action == ServerOsAction.rollback
                ? l.serverOsRollbackDo
                : l.serverOsInstall,
            onPressed: () => Navigator.pop(dialog, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _restarting = DateTime.now();
    _before = _os?.version;
    await _run((s) => s.osUpdateDo(action));
  }

  String _when(DateTime t) {
    final m = MaterialLocalizations.of(context);
    final local = t.toLocal();
    final time = clockTimeOf(context, local);
    final now = DateTime.now();
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return time;
    }
    return '${m.formatShortMonthDay(local)}, $time';
  }

  /// The maintenance window, from and to by the server's clock.
  static (String, String) _window(ServerOsUpdate os) {
    final parts = os.window.split('-');
    return (parts.first, parts.last);
  }

  /// What is going on, in one line.
  (IconData, String) _headline(ServerOsUpdate os) {
    final l = context.l10n;
    final next = os.availableName;
    final (from, to) = _window(os);
    if (_restarting != null && os.operation == null) {
      return (Icons.restart_alt, l.serverOsRestarting);
    }
    switch (os.operation) {
      case 'check':
        return (Icons.sync, l.serverOsChecking);
      case 'download':
        return (Icons.downloading, l.serverOsDownloading);
      case 'apply' || 'switch':
        return (Icons.system_update_alt, l.serverOsInstalling);
      case 'rollback':
        return (Icons.history, l.serverOsRollingBack);
    }
    if (os.installLater) {
      return (Icons.schedule, l.serverOsScheduled(from, to, next ?? ''));
    }
    return switch (os.state) {
      ServerOsState.upToDate => (
        Icons.check_circle_outline,
        l.serverOsUpToDate,
      ),
      ServerOsState.available || ServerOsState.downloaded => (
        Icons.system_update_alt,
        next == null ? l.serverOsAvailable : l.serverOsAvailableVersion(next),
      ),
      ServerOsState.staged => (Icons.restart_alt, l.serverOsStaged),
      ServerOsState.rollbackQueued => (Icons.history, l.serverOsRollbackQueued),
      ServerOsState.unknown => (Icons.help_outline, l.serverOsUnknown),
    };
  }

  @override
  Widget build(BuildContext context) {
    final os = _os;
    if (os == null) return const SizedBox.shrink();
    final l = context.l10n;
    final theme = Theme.of(context);
    final working = _restarting != null || os.operation != null;
    final idle = !_busy && !working;
    final (icon, headline) = _headline(os);
    final (from, to) = _window(os);
    final waits = switch (os.state) {
      ServerOsState.available ||
      ServerOsState.downloaded ||
      ServerOsState.staged => true,
      _ => false,
    };
    return Column(
      key: const ValueKey('server-os'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const RowsHeading('Kinolune OS'), // l10n-ignore
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 64,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: working ? KColors.lens : KColors.overlay(.08),
                  ),
                  child: working
                      ? PaMoonRing(
                          busy: true,
                          inset: 4,
                          scale: 1.4,
                          child: Center(
                            child: Icon(icon, size: 26, color: KColors.onArt),
                          ),
                        )
                      : Icon(icon, size: 26, color: KColors.textPrimary),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        headline,
                        key: const ValueKey('server-os-state'),
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (os.versionName case final v?) l.serverOsVersion(v),
                        if (os.lastCheck case final t?)
                          l.serverOsChecked(_when(t)),
                      ].join('. '),
                      key: const ValueKey('server-os-version'),
                      style: rowDetailStyle(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (osUpdateErrorText(l, os) case final e? when !working)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-os-last-error'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        // Nothing to press until it is done.
        if (!working) ...[
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                if (waits)
                  KButton(
                    key: const ValueKey('server-os-install'),
                    icon: Icons.system_update_alt_rounded,
                    label: l.serverOsInstall,
                    onPressed: idle
                        ? () => _restart(
                            ServerOsAction.install,
                            l.serverOsInstallConfirm(os.availableName ?? ''),
                          )
                        : null,
                  ),
                if (os.installLater)
                  KButton(
                    key: const ValueKey('server-os-cancel'),
                    icon: Icons.event_busy,
                    label: l.serverOsCancel,
                    onPressed: idle
                        ? () => _run((s) => s.osUpdateDo(ServerOsAction.cancel))
                        : null,
                  )
                else if (waits)
                  KButton(
                    key: const ValueKey('server-os-later'),
                    icon: Icons.schedule,
                    label: l.serverOsInstallLater(from, to),
                    onPressed: idle
                        ? () => _run(
                            (s) => s.osUpdateDo(ServerOsAction.installLater),
                          )
                        : null,
                  ),
                KButton(
                  key: const ValueKey('server-os-check'),
                  icon: Icons.refresh_rounded,
                  label: l.serverOsCheck,
                  onPressed: idle
                      ? () => _run((s) => s.osUpdateDo(ServerOsAction.check))
                      : null,
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        SettingsChoiceTile<String>(
          key: const ValueKey('server-os-auto'),
          icon: Icons.autorenew,
          title: l.serverOsAuto,
          value: os.auto,
          options: const ['off', 'download', 'install'],
          label: (v) => switch (v) {
            'off' => l.serverOsAutoOff,
            'download' => l.serverOsAutoDownload,
            _ => l.serverOsAutoInstall(from, to),
          },
          onChanged: (v) {
            if (idle) unawaited(_run((s) => s.setOsUpdate(auto: v)));
          },
        ),
        SettingsChoiceTile<String>(
          key: const ValueKey('server-os-channel'),
          icon: Icons.alt_route,
          title: l.serverOsChannel,
          hint: l.serverOsChannelHint,
          value: os.channel,
          options: const ['stable', 'beta'],
          label: (v) =>
              v == 'beta' ? l.serverOsChannelBeta : l.serverOsChannelStable,
          onChanged: (v) {
            if (idle) unawaited(_run((s) => s.setOsUpdate(channel: v)));
          },
        ),
        // Seldom needed: a row at the end, not a button beside «Install».
        if (os.previousName case final previous?
            when !working && os.state != ServerOsState.rollbackQueued)
          SettingsTile(
            key: const ValueKey('server-os-rollback'),
            icon: Icons.history_rounded,
            title: l.serverOsRollback(previous),
            onTap: idle
                ? () => _restart(
                    ServerOsAction.rollback,
                    l.serverOsRollbackConfirm(previous),
                  )
                : null,
          ),
        if (_error case final e?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-os-error'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
