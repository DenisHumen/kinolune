// SPDX-License-Identifier: MPL-2.0
//
// UI-086: «О сервере» in «Настройки → Сервер → <сервер>»: the version, how
// it was installed and on what system, the address, the memory and the
// disks the libraries are on, with what is free, and how many devices watch
// now: a number, not who and what. SRV-035: whether the server updates
// itself at night, and what the last night brought. The owner alone sees it.
// What the server does not know, or an older one does not say, is not
// there.

import 'dart:async';

import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../files/files_dialogs.dart' show askFileName;
import '../l10n/l10n.dart';
import '../offline/offline_ui.dart' show formatOfflineSize;
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/cards.dart' show KProgressBar;
import '../widgets/k_switch.dart';
import '../widgets/thing_row.dart';

/// A disk with less than this share free is told in words and colour.
const _tight = .05;

class ServerMachineSection extends StatefulWidget {
  const ServerMachineSection({
    super.key,
    required this.session,
    this.revision = 0,
    this.onRenamed,
  });

  final ServerSession session;

  /// Bumped by the screen when the server says something changed.
  final int revision;

  /// The owner renamed the server: the old name and the new one.
  final Future<void> Function(String before, String now)? onRenamed;

  @override
  State<ServerMachineSection> createState() => _ServerMachineSectionState();
}

class _ServerMachineSectionState extends State<ServerMachineSection> {
  ServerMachine? _machine;
  ServerNightUpdate? _night;

  /// Someone begins and stops to watch while the page is open.
  late final Timer _again = Timer.periodic(
    const Duration(seconds: 20),
    (_) => unawaited(_load()),
  );

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _again;
  }

  @override
  void dispose() {
    _again.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(ServerMachineSection old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision || old.session != widget.session) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final m = await widget.session.machine();
      if (mounted) setState(() => _machine = m);
    } catch (e) {
      // The page itself says when the server is away.
      debugPrint('Computer of the server not read: $e');
    }
    try {
      final n = await widget.session.nightUpdate();
      if (mounted) setState(() => _night = n);
    } catch (e) {
      debugPrint('Nightly update of the server not read: $e');
    }
  }

  Future<void> _switchNight(ServerNightUpdate before, bool on) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    // The switch moves under the finger; it goes back if the server says no.
    setState(
      () => _night = ServerNightUpdate(
        enabled: on,
        result: before.result,
        version: before.version,
        at: before.at,
      ),
    );
    try {
      final now = await widget.session.setNightUpdate(enabled: on);
      if (mounted) setState(() => _night = now);
    } catch (e) {
      debugPrint('Nightly update not switched: $e');
      if (mounted) setState(() => _night = before);
      messenger
        ?..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.serverNightSwitchFailed)));
    }
  }

  String _nightDetail(AppLocalizations l, ServerNightUpdate n) {
    if (!n.enabled) return l.serverNightOff;
    final at = n.at;
    final version = n.version;
    return switch (n.result) {
      ServerNightResult.waiting => l.serverNightWaiting,
      ServerNightResult.current => l.serverNightCurrent,
      ServerNightResult.updated when at != null => l.serverNightUpdated(
        DateFormat.MMMMd(Localizations.localeOf(context).toLanguageTag())
            .format(at),
        version,
      ),
      ServerNightResult.updated => l.serverNightCurrent,
      ServerNightResult.failed => l.serverNightFailed(version),
      ServerNightResult.busy => l.serverNightBusy(version),
      ServerNightResult.unverified => l.serverNightUnverified(version),
      ServerNightResult.unreachable => l.serverNightUnreachable,
    };
  }

  Future<void> _rename(ServerMachine m) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final name = await askFileName(
      context,
      title: l.serverMachineRename,
      label: l.serverMachineName,
      initial: m.name,
    );
    if (name == null || name == m.name) return;
    try {
      final now = await widget.session.renameServer(name);
      await widget.onRenamed?.call(m.name, now);
      if (mounted) await _load();
    } catch (e) {
      debugPrint('Server not renamed: $e');
      messenger
        ?..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.serverMachineRenameFailed)));
    }
  }

  String _kind(AppLocalizations l, ServerMachine m) => switch (m.kind) {
    ServerMachineKind.kinoluneOs => m.system ?? 'Kinolune OS', // l10n-ignore
    ServerMachineKind.container => 'Docker', // l10n-ignore
    ServerMachineKind.service => m.system ?? l.serverMachineService,
  };

  @override
  Widget build(BuildContext context) {
    final m = _machine;
    if (m == null) return const SizedBox.shrink();
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    String size(int bytes) => formatOfflineSize(l, locale, bytes);
    final memory = m.memoryTotal;
    return Column(
      key: const ValueKey('server-machine'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RowsHeading(l.serverMachineTitle),
        if (m.name.isNotEmpty)
          ThingRow(
            key: const ValueKey('server-machine-name'),
            picture: const ThingPicture(icon: Icons.badge_outlined),
            title: m.name,
            detail: l.serverMachineNameDetail,
            trailing: const RowChevron(),
            onTap: () => unawaited(_rename(m)),
          ),
        ThingRow(
          key: const ValueKey('server-machine-system'),
          picture: const ThingPicture(icon: Icons.dns_outlined),
          title: _kind(l, m),
          detail: [
            l.serverMachineVersion(m.version),
            Uri.tryParse(widget.session.address)?.authority ??
                widget.session.address,
          ].join(' · '),
        ),
        if (_night case final n?)
          MergeSemantics(
            child: ThingRow(
              key: const ValueKey('server-night-update'),
              picture: const ThingPicture(icon: Icons.nightlight_outlined),
              title: l.serverNightTitle,
              detail: _nightDetail(l, n),
              detailLines: 3,
              onTap: () => _switchNight(n, !n.enabled),
              toggled: n.enabled,
              // The row speaks and takes the focus for it (network_panel).
              trailing: ExcludeFocus(
                child: ExcludeSemantics(
                  child: KSwitch(
                    value: n.enabled,
                    onChanged: (on) => _switchNight(n, on),
                  ),
                ),
              ),
            ),
          ),
        if (m.watching > 0)
          ThingRow(
            key: const ValueKey('server-machine-watching'),
            picture: const ThingPicture(icon: Icons.play_circle_outline),
            title: l.serverMachineWatching(m.watching),
            detail: l.serverMachineWatchingDetail,
          ),
        if (memory != null && memory > 0)
          ThingRow(
            key: const ValueKey('server-machine-memory'),
            picture: const ThingPicture(icon: Icons.memory_rounded),
            title: l.serverMachineMemory,
            detail: l.serverMachineFree(
              size(m.memoryAvailable ?? 0),
              size(memory),
            ),
          ),
        for (final d in m.disks)
          ThingRow(
            key: ValueKey('server-machine-disk-${d.path}'),
            picture: const ThingPicture(icon: Icons.storage_rounded),
            title: d.path,
            below: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  [
                    l.serverMachineFree(size(d.available), size(d.total)),
                    if (d.freeShare < _tight) l.serverMachineTight,
                  ].join(' · '),
                  style: d.freeShare < _tight
                      ? rowDetailStyle(context)
                            ?.copyWith(color: KColors.statusProblem)
                      : rowDetailStyle(context),
                ),
                const SizedBox(height: 6),
                ExcludeSemantics(child: KProgressBar(value: 1 - d.freeShare)),
              ],
            ),
          ),
      ],
    );
  }
}
