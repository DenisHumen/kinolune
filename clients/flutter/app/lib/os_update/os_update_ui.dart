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

import '../l10n/l10n.dart';
import '../screens/detail_sections.dart' show formatSize;
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/calm_error.dart';
import '../widgets/focusable.dart';
import '../widgets/k_overlays.dart';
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
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          right: 20,
          top: MediaQuery.paddingOf(context).top + 64,
          child: AnimatedSwitcher(
            duration: reduce ? Duration.zero : KMotion.page,
            child: v == null
                ? const SizedBox.shrink()
                : _Notice(
                    key: ValueKey('os-update-notice-$v'),
                    version: v,
                    onOpen: () {
                      _hide?.cancel();
                      setState(() => _shown = null);
                      unawaited(showOsUpdateMenu(context, _c!));
                    },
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
    final theme = Theme.of(context);
    final text = context.l10n.osUpdateNotice(version);
    return Semantics(
      liveRegion: true,
      button: true,
      label: text,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: PaGlass(
          level: PaGlassLevel.thick,
          borderRadius: BorderRadius.circular(
            KDensity.of(context).controlRadius,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.system_update_alt, size: 20),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(text, style: theme.textTheme.bodyMedium),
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
        final label = l.osUpdateNotice(c.state?.availableVersion ?? '');
        final icon = Tooltip(
          message: label,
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
  return showKSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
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
    final ok = await showKDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l.serverOsRollbackConfirm(version)),
        content: Text(l.osUpdateRollbackNote),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('os-update-rollback-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.serverOsRollbackDo),
          ),
        ],
      ),
    );
    if (ok == true) await c.act(ServerOsAction.rollback);
  }

  String? _failure(AppLocalizations l) {
    final f = c.failure;
    if (f == null) return null;
    if (f is OsUpdateRefused) {
      return switch (f.code) {
        'forbidden' => l.osUpdateForbidden,
        'busy' => l.serverOsBusy,
        'halted' => l.osUpdateHalted,
        _ => l.osUpdateFailed(f.message),
      };
    }
    return l.osUpdateFailed('$f');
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
    final next = os?.availableVersion ?? '';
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

    return SingleChildScrollView(
      key: const ValueKey('os-update-menu'),
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.osUpdateTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          if (os?.version case final v?)
            Text(l.osUpdateCurrent(v), style: secondary),
          const SizedBox(height: 20),
          Semantics(
            liveRegion: true,
            child: Text(
              headline,
              key: const ValueKey('os-update-headline'),
              style: theme.textTheme.titleMedium,
            ),
          ),
          if (working) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(key: ValueKey('os-update-progress')),
          ],
          if (state == ServerOsState.available && !working) ...[
            const SizedBox(height: 8),
            Text(
              [
                if (os?.downloadSize case final size?)
                  l.osUpdateSize(
                    formatSize(l, Localizations.localeOf(context), size),
                  ),
                l.osUpdateDuration,
              ].join(' '),
              key: const ValueKey('os-update-size'),
              style: secondary,
            ),
            const SizedBox(height: 20),
            KButton(
              key: const ValueKey('os-update-do'),
              primary: true,
              expand: true,
              autofocus: true,
              icon: Icons.system_update_alt,
              label: l.osUpdateDo,
              onPressed: () => c.act(ServerOsAction.download),
            ),
          ],
          if (ready && !working) ...[
            const SizedBox(height: 8),
            Text(l.osUpdateRebootNote, style: secondary),
            const SizedBox(height: 20),
            KButton(
              key: const ValueKey('os-update-reboot'),
              primary: true,
              expand: true,
              autofocus: true,
              icon: Icons.restart_alt,
              label: l.osUpdateRebootNow,
              onPressed: () => c.act(ServerOsAction.install),
            ),
            const SizedBox(height: 10),
            if (os!.installLater)
              KButton(
                key: const ValueKey('os-update-cancel'),
                expand: true,
                icon: Icons.event_busy,
                label: l.serverOsCancel,
                onPressed: () => c.act(ServerOsAction.cancel),
              )
            else
              KButton(
                key: const ValueKey('os-update-later'),
                expand: true,
                icon: Icons.schedule,
                label: l.osUpdateRebootLater,
                onPressed: () => c.act(ServerOsAction.installLater),
              ),
          ],
          if (state == ServerOsState.upToDate && !working) ...[
            const SizedBox(height: 20),
            KButton(
              key: const ValueKey('os-update-check'),
              expand: true,
              autofocus: true,
              icon: Icons.refresh,
              label: l.serverOsCheck,
              onPressed: () => c.act(ServerOsAction.check),
            ),
          ],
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
            const SizedBox(height: 24),
            Text(l.osUpdateNotes, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Text(
              notes,
              key: const ValueKey('os-update-notes'),
              style: theme.textTheme.bodyMedium,
            ),
          ],
          if (os?.previousVersion case final prev?
              when !working && state != ServerOsState.rollbackQueued) ...[
            const SizedBox(height: 24),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('os-update-rollback'),
                icon: const Icon(Icons.history, size: 18),
                label: Text(l.serverOsRollback(prev)),
                onPressed: () => _rollback(prev),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
