// SPDX-License-Identifier: MPL-2.0
//
// «Продолжить на…» and «Забрать сюда» (MUS-015): a button for Now Playing
// and the music screen, and the sheet with the family's online devices.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../../l10n/l10n.dart';
import '../../screens/detail_actions.dart' show DetailRoundButton;
import '../../services/app_services.dart';
import '../../sync/device_sync.dart';
import '../../widgets/k_overlays.dart';
import 'music_handoff.dart';

IconData _icon(SyncDeviceKind k) => switch (k) {
  SyncDeviceKind.phone => Icons.smartphone,
  SyncDeviceKind.tablet => Icons.tablet_mac,
  SyncDeviceKind.tv => Icons.tv,
  SyncDeviceKind.desktop => Icons.computer,
  SyncDeviceKind.server => Icons.dns,
};

/// Opens the sheet of [MusicHandoffController] devices.
Future<void> showMusicHandoffSheet(BuildContext context) {
  final handoff = Services.read(context).musicHandoff;
  return showKSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    builder: (_) => MusicHandoffSheet(handoff: handoff),
  );
}

/// The «devices» button: hidden without sync.
class MusicHandoffButton extends StatelessWidget {
  const MusicHandoffButton({super.key, this.color});

  final Color? color;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    if (!services.sync.available || !services.sync.paired) {
      return const SizedBox.shrink();
    }
    // On a page it is one of its round buttons, in the player a word of the
    // quiet row.
    if (color == null) {
      return DetailRoundButton(
        key: const ValueKey('music-handoff-button'),
        icon: Icons.devices_outlined,
        label: context.l10n.musicHandoffTitle,
        onPressed: () => unawaited(showMusicHandoffSheet(context)),
      );
    }
    return IconButton(
      key: const ValueKey('music-handoff-button'),
      icon: const Icon(Icons.devices_outlined),
      color: color,
      tooltip: context.l10n.musicHandoffTitle,
      onPressed: () => unawaited(showMusicHandoffSheet(context)),
    );
  }
}

/// Online devices of the family: continue the music there, or take it
/// from there.
class MusicHandoffSheet extends StatefulWidget {
  const MusicHandoffSheet({super.key, required this.handoff});

  final MusicHandoffController handoff;

  @override
  State<MusicHandoffSheet> createState() => _MusicHandoffSheetState();
}

class _MusicHandoffSheetState extends State<MusicHandoffSheet> {
  String? _busy;

  Future<void> _run(
    String key,
    Future<bool> Function() f,
    String done,
    String failed,
  ) async {
    setState(() => _busy = key);
    var ok = false;
    try {
      ok = await f();
    } catch (e) {
      debugPrint('Music handoff failed: ${e.runtimeType}');
    }
    if (!mounted) return;
    setState(() => _busy = null);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (ok) Navigator.of(context).maybePop();
    messenger?.showSnackBar(SnackBar(content: Text(ok ? done : failed)));
  }

  /// What the row is, or the ring while its device answers.
  Widget _lead(String key, IconData icon) => _busy == key
      ? const SizedBox.square(dimension: 24, child: PaMoonRing(busy: true))
      : Icon(icon);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final h = widget.handoff;
    final devices = h.targets();
    final canSend = h.player.hasQueue;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Text(
                l.musicHandoffTitle,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (devices.isEmpty)
              Padding(
                key: const ValueKey('music-handoff-empty'),
                padding: const EdgeInsets.all(16),
                child: Text(l.musicHandoffNoDevices),
              ),
            for (final d in devices) ...[
              if (canSend)
                KChoiceTile(
                  key: ValueKey('music-handoff-to-${d.id}'),
                  leading: _lead('to-${d.id}', _icon(d.kind)),
                  title: Text(l.musicHandoffContinueOn(d.name)),
                  selected: false,
                  onTap: _busy != null
                      ? null
                      : () => _run(
                          'to-${d.id}',
                          () => h.continueOn(d),
                          l.musicHandoffSentTitle(d.name),
                          l.musicHandoffFailed,
                        ),
                ),
              KChoiceTile(
                key: ValueKey('music-handoff-from-${d.id}'),
                leading: _lead(
                  'from-${d.id}',
                  Icons.download_for_offline_outlined,
                ),
                title: Text(l.musicHandoffTakeFrom(d.name)),
                selected: false,
                onTap: _busy != null
                    ? null
                    : () => _run(
                        'from-${d.id}',
                        () => h.pullFrom(d),
                        l.musicHandoffReceivedTitle(d.name),
                        l.musicHandoffNothingThere(d.name),
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
