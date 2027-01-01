// SPDX-License-Identifier: MPL-2.0
//
// Updates of Kinolune OS on the device's own screen (DIST-036): a short
// notice in the top right corner when a new version comes out, an icon by
// the network icon on Home while an update waits, and the update menu: one
// big «Update» button, what is new, the size and the time it takes, then
// «Restart now» or «Later». Nothing installs without a press, except the
// automatic mode the owner turned on in the admin.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../errors/friendly_errors.dart';
import '../l10n/l10n.dart';
import '../screens/detail_sections.dart' show formatSize;
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../widgets/calm_error.dart';
import '../widgets/device_art.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/notice_capsule.dart';
import '../widgets/thing_row.dart';
import 'local_os_update.dart';
import 'os_update_controller.dart';
import 'os_update_error.dart';

/// How long the notice stays (the task asks for 3–5 s).
const kOsUpdateNoticeTime = Duration(seconds: 4);

/// The notice over [child]: in the top right corner, for
/// [kOsUpdateNoticeTime]; a press opens the menu. It takes no focus, so a
/// remote keeps its place; on a TV the icon on Home opens the menu.
class OsUpdateNoticeHost extends StatefulWidget {
  const OsUpdateNoticeHost({super.key, required this.child});

  final Widget child;

  @override
  State<OsUpdateNoticeHost> createState() => _OsUpdateNoticeHostState();
}

class _OsUpdateNoticeHostState extends State<OsUpdateNoticeHost> {
  OsUpdateController? _c;
  String? _shown;
  Timer? _hide;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = Services.read(context).osUpdates;
    if (c == _c) return;
    _c?.removeListener(_changed);
    _c = c?..addListener(_changed);
    _changed();
  }

  void _changed() {
    final v = _c?.notice;
    if (v == null || v == _shown) return;
    _c!.dismissNotice();
    _hide?.cancel();
    _hide = Timer(kOsUpdateNoticeTime, () {
      if (mounted) setState(() => _shown = null);
    });
    if (mounted) setState(() => _shown = v);
  }

  @override
  void dispose() {
    _hide?.cancel();
    _c?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _shown;
    final reduce = PaMotion.of(context).reduceMotion;
    final d = KDensity.of(context);
    final compact = d.isCompact(context);
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          // Where every notice stands (notice_host.dart).
          left: 8,
          right: compact ? 8 : d.pageInsets.right,
          top:
              MediaQuery.paddingOf(context).top +
              (compact ? 8 : (d.isTv ? 92 : 78)),
          child: Align(
            alignment: compact ? Alignment.topCenter : Alignment.topRight,
            heightFactor: 1,
            child: AnimatedSwitcher(
              duration: reduce ? Duration.zero : KMotion.page,
              child: v == null
                  ? const SizedBox.shrink()
                  : _Notice(
                      key: ValueKey('os-update-notice-$v'),
                      version: _c?.state?.availableName ?? v,
                      onOpen: () {
                        _hide?.cancel();
                        setState(() => _shown = null);
                        unawaited(showOsUpdateMenu(context, _c!));
                      },
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.version, required this.onOpen});

  final String version;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final text = context.l10n.osUpdateNotice(version);
    return Semantics(
      liveRegion: true,
      button: true,
      label: text,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: NoticeCapsule(
          hug: true,
          leading: const NoticeSign(Icons.system_update_alt_rounded),
          title: text,
          titleLines: 2,
          onTap: onOpen,
        ),
      ),
    );
  }
}

/// The icon by the network icon on Home while an update waits; nothing
/// otherwise. A remote reaches it with focus.
class OsUpdateButton extends StatelessWidget {
  const OsUpdateButton({super.key, this.size = 22, this.gap = 0});

  final double size;

  /// Space after the icon, only while it is shown.
  final double gap;

  @override
  Widget build(BuildContext context) {
    final c = Services.of(context).osUpdates;
    if (c == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (!c.hasUpdate) return const SizedBox.shrink();
        final l = context.l10n;
        final label = l.osUpdateNotice(c.state?.availableName ?? '');
        final icon = Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: KFocusable(
            key: const ValueKey('os-update-icon'),
            onActivate: () => showOsUpdateMenu(context, c),
            focusScale: 1.08,
            light: false,
            radius: 999,
            semanticLabel: label,
            builder: (context, focused) => AnimatedContainer(
              duration: KMotion.focus,
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: focused
                    ? KColors.focusFill
                    : KColors.sunken.withValues(alpha: .35),
              ),
              child: Icon(
                Icons.system_update_alt,
                size: size,
                color: focused ? KColors.focusLabel : KColors.onArt,
              ),
            ),
          ),
        );
        if (gap == 0) return icon;
        return Padding(
          padding: EdgeInsetsDirectional.only(end: gap),
          child: icon,
        );
      },
    );
  }
}

/// The icons of the top right corner of Home: the update (DIST-036), then
/// Wi-Fi and network (DIST-032).
class SystemStatusButtons extends StatelessWidget {
  const SystemStatusButtons({super.key, required this.network});

  /// The network icon of this layout.
  final Widget network;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The gap belongs to the update icon: without an update the corner
        // looks exactly as before.
        const OsUpdateButton(size: 20, gap: 8),
        network,
      ],
    );
  }
}

/// Opens the update menu: a sheet on a phone, a centred window on a TV.
Future<void> showOsUpdateMenu(BuildContext context, OsUpdateController c) {
  return showKForm<void>(
    context: context,
    maxWidth: 500,
    builder: (_) => OsUpdateMenu(controller: c),
  );
}

class OsUpdateMenu extends StatefulWidget {
  const OsUpdateMenu({super.key, required this.controller});

  final OsUpdateController controller;

  @override
  State<OsUpdateMenu> createState() => _OsUpdateMenuState();
}

class _OsUpdateMenuState extends State<OsUpdateMenu> {
  OsUpdateController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.watch();
  }

  @override
  void dispose() {
    c.unwatch();
    super.dispose();
  }

  Future<void> _rollback(String version) async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: l.serverOsRollbackConfirm(version),
      message: l.osUpdateRollbackNote,
      confirmLabel: l.serverOsRollbackDo,
      confirmKey: const ValueKey('os-update-rollback-confirm'),
    );
    if (ok) await c.act(ServerOsAction.rollback);
  }

  String? _failure(AppLocalizations l) {
    final f = c.failure;
    if (f == null) return null;
    if (f is OsUpdateRefused) {
      return switch (f.code) {
        'forbidden' => l.osUpdateForbidden,
        'busy' => l.serverOsBusy,
        'halted' => l.osUpdateHalted,
        _ => l.osUpdateFailed(errorText(l, f.code)),
      };
    }
    return l.osUpdateFailed(errorTextOf(l, f));
  }

  String _notes(Map<String, String> notes) {
    if (notes.isEmpty) return '';
    final lang = Localizations.localeOf(context).languageCode;
    return notes[lang] ?? notes['en'] ?? notes.values.first;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      color: KColors.textSecondary,
    );
    final os = c.state;
    final next = os?.availableName ?? '';
    final working = c.restarting || c.sending || os?.operation != null;
    final parts = (os?.window ?? '').split('-');
    final (from, to) = (parts.first, parts.last);

    // What goes on, or what waits.
    final String headline;
    if (c.restarting) {
      headline = l.osUpdateRestarting;
    } else if (os?.operation case final op?) {
      headline = switch (op) {
        'check' => l.serverOsChecking,
        'download' => l.serverOsDownloading,
        'rollback' => l.serverOsRollingBack,
        _ => l.serverOsInstalling,
      };
    } else if (os == null) {
      headline = l.serverOsUnknown;
    } else {
      headline = switch (os.state) {
        ServerOsState.available => l.osUpdateNotice(next),
        ServerOsState.downloaded || ServerOsState.staged =>
          os.installLater
              ? l.serverOsScheduled(from, to, next)
              : l.osUpdateReady(next),
        ServerOsState.upToDate => l.serverOsUpToDate,
        ServerOsState.rollbackQueued => l.serverOsRollbackQueued,
        ServerOsState.unknown => l.serverOsUnknown,
      };
    }
    final state = os?.state;
    final ready =
        state == ServerOsState.downloaded || state == ServerOsState.staged;
    final notes = os == null ? '' : _notes(os.notes);
    final failure = _failure(l);

    final tv = KDensity.of(context).isTv;
    final quietly = !working && !ready && state != ServerOsState.available;
    final previous = !working && state != ServerOsState.rollbackQueued
        ? os?.previousName
        : null;
    return FormWindow(
      key: const ValueKey('os-update-menu'),
      title: l.osUpdateTitle,
      cancelLabel: l.networkClose,
      // «Later» is the way out then.
      closes: working || !ready || os!.installLater,
      // One thing to do now, the quieter one beside it.
      main: working
          ? null
          : state == ServerOsState.available
          ? FormAction(
              key: const ValueKey('os-update-do'),
              autofocus: true,
              icon: Icons.download_rounded,
              label: l.osUpdateDo,
              onPressed: () => c.act(ServerOsAction.download),
            )
          : ready
          ? FormAction(
              key: const ValueKey('os-update-reboot'),
              autofocus: true,
              icon: Icons.restart_alt_rounded,
              label: l.osUpdateRebootNow,
              onPressed: () => c.act(ServerOsAction.install),
            )
          : null,
      other: working
          ? null
          : ready && !os!.installLater
          ? KButton(
              key: const ValueKey('os-update-later'),
              tall: true,
              icon: Icons.schedule_rounded,
              label: l.osUpdateRebootLater,
              onPressed: () => c.act(ServerOsAction.installLater),
            )
          : state == ServerOsState.upToDate
          ? KButton(
              key: const ValueKey('os-update-check'),
              autofocus: true,
              icon: Icons.refresh_rounded,
              label: l.serverOsCheck,
              onPressed: () => c.act(ServerOsAction.check),
            )
          : null,
      children: [
        if (!tv) const SizedBox(height: 4),
        Center(
          child: DeviceArt(
            key: working ? const ValueKey('os-update-progress') : null,
            kind: SyncDeviceKind.server,
            height: tv ? 92 : 132,
            lit: !c.restarting,
            busy: working,
            icon: quietly && state == ServerOsState.upToDate
                ? Icons.check_rounded
                : null,
          ),
        ),
        SizedBox(height: tv ? 12 : 18),
        Semantics(
          liveRegion: true,
          child: Text(
            headline,
            key: const ValueKey('os-update-headline'),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
        ),
        const SizedBox(height: 6),
        if (os?.versionName case final v?)
          Text(
            l.osUpdateCurrent(v),
            textAlign: TextAlign.center,
            style: secondary,
          ),
        if (state == ServerOsState.available && !working)
          Text(
            [
              if (os?.downloadSize case final size?)
                l.osUpdateSize(
                  formatSize(l, Localizations.localeOf(context), size),
                ),
              l.osUpdateDuration,
            ].join(' '),
            key: const ValueKey('os-update-size'),
            textAlign: TextAlign.center,
            style: secondary,
          ),
        if (ready && !working)
          Text(
            l.osUpdateRebootNote,
            textAlign: TextAlign.center,
            style: secondary,
          ),
        if (failure != null) ...[
          const SizedBox(height: 12),
          CalmErrorText(
            failure,
            textKey: const ValueKey('os-update-failure'),
            style: theme.textTheme.bodyMedium,
          ),
        ] else if (osUpdateErrorText(l, os) case final e? when !working) ...[
          const SizedBox(height: 12),
          CalmErrorText(
            e,
            textKey: const ValueKey('os-update-last-error'),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (notes.isNotEmpty && os?.state != ServerOsState.upToDate) ...[
          SizedBox(height: tv ? 14 : 24),
          Text(l.osUpdateNotes, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Text(
            notes,
            key: const ValueKey('os-update-notes'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        ],
        if (ready && !working && os!.installLater) ...[
          const SizedBox(height: 14),
          FormOutset(
            child: ThingRow(
              key: const ValueKey('os-update-cancel'),
              picture: const ThingPicture(
                icon: Icons.event_busy_rounded,
                size: 36,
              ),
              title: l.serverOsCancel,
              onTap: () => c.act(ServerOsAction.cancel),
            ),
          ),
        ],
        if (previous case final prev?) ...[
          SizedBox(height: tv ? 8 : 18),
          FormOutset(
            child: ThingRow(
              key: const ValueKey('os-update-rollback'),
              picture: const ThingPicture(
                icon: Icons.history_rounded,
                size: 36,
              ),
              title: l.serverOsRollback(prev),
              onTap: () => _rollback(prev),
              trailing: const RowChevron(),
            ),
          ),
        ],
      ],
    );
  }
}
