// SPDX-License-Identifier: MPL-2.0
//
// «Состояние подключений» (UI-053, ADR-0157 §8), advanced settings: every
// source and server the core's monitor watches (NET-024) with its status,
// round trip and last answer; the sync channels with the changes waiting
// on this device and the last successful sync; the history of status
// changes. One column; on a TV every row takes the remote's focus.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/availability.dart';
import '../sources/source_text.dart';
import '../widgets/availability_status.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';

/// Opens «Состояние подключений» over the current page.
Future<void> openConnectionStatus(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => const ConnectionStatusScreen()));

/// How many status changes the history shows, newest first.
const connectionHistoryShown = 50;

class ConnectionStatusScreen extends StatefulWidget {
  const ConnectionStatusScreen({super.key});

  @override
  State<ConnectionStatusScreen> createState() => _ConnectionStatusScreenState();
}

class _ConnectionStatusScreenState extends State<ConnectionStatusScreen> {
  SyncChannelsModel? _channels;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    final m = _channels;
    if (m == null ||
        m.availability != services.availability ||
        m.sync != services.sync) {
      m?.dispose();
      _channels = SyncChannelsModel(services.availability, services.sync);
    }
  }

  @override
  void dispose() {
    _channels?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final availability = services.availability;
    return ListenableBuilder(
      listenable: Listenable.merge([availability, _channels]),
      builder: (context, _) {
        final targets = availability.targets;
        final channels = _channels!;
        final history = availability.history().reversed.take(
          connectionHistoryShown,
        );
        // A handful of rows and at most [connectionHistoryShown] lines: one
        // column, built at once.
        return SettingsPage(
          key: const ValueKey('connection-status-page'),
          scrollKey: const ValueKey('connection-status-list'),
          icon: Icons.network_check,
          title: l.availabilityScreenTitle,
          children: [
            const SyncPausedPlate(openOnActivate: false),
            SettingsSection(
              key: const ValueKey('connection-status-targets'),
              icon: Icons.lan_outlined,
              title: l.availabilitySectionTargets,
              rowIcons: true,
              children: [
                if (targets.isEmpty) SettingsNote(l.availabilityNothing),
                for (final t in targets) _TargetTile(target: t),
              ],
            ),
            SettingsSection(
              key: const ValueKey('connection-status-sync'),
              icon: Icons.sync,
              title: l.availabilitySectionSync,
              rowIcons: true,
              children: [
                // BUG-614: a device alone keeps its changes for the one that
                // joins later; hundreds "waiting" looked like a fault.
                if (!services.sync.paired)
                  SettingsNote(l.availabilitySyncAlone)
                else ...[
                  SettingsTile(
                    key: const ValueKey('connection-status-outbox'),
                    icon: Icons.outbox_outlined,
                    title: l.availabilityOutbox,
                    value: '${channels.outbox}',
                  ),
                  if (channels.folder.enabled)
                    SettingsTile(
                      key: const ValueKey('connection-status-folder-outbox'),
                      icon: Icons.drive_folder_upload_outlined,
                      title: l.availabilityFolderOutbox,
                      value: '${channels.folder.pending}',
                    ),
                  for (final c in channels.channels) _ChannelTile(channel: c),
                ],
              ],
            ),
            SettingsSection(
              key: const ValueKey('connection-status-history'),
              icon: Icons.history,
              title: l.availabilitySectionHistory,
              rowIcons: true,
              children: [
                if (history.isEmpty)
                  SettingsNote(l.availabilityHistoryEmpty)
                else
                  for (final h in history) _HistoryTile(transition: h),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// The dot of a status in the place of a row's sign. The row says the status
/// in words, so a screen reader does not hear it from the dot too (BUG-402).
Widget _dot(Availability status) => ExcludeSemantics(
  child: SizedBox.square(
    dimension: 24,
    child: Center(child: AvailabilityDot(status)),
  ),
);

/// What a target is: the kind of a source, a device of the family, the
/// own server or a hub.
String availabilityKindText(BuildContext context, TargetAvailability t) {
  final l = context.l10n;
  final services = Services.of(context);
  final sourceId = t.sourceId;
  if (sourceId != null) {
    final s = services.managedSource(sourceId);
    if (s != null) return sourceTypeLabel(l, s.type);
  }
  return switch (t.kind) {
    'sync-peer' => l.availabilityKindDevice, // l10n-ignore
    'kinolune' => l.availabilityKindServer(kAppName), // l10n-ignore
    'sync-hub' => l.availabilityKindHub, // l10n-ignore
    _ => t.kind.toUpperCase(),
  };
}

/// A server, a source or a device: how it is now at the end of its row, what
/// is known about it under the name. One that cannot be used says why and
/// holds the one button that helps; a working one is asked again on a tap.
class _TargetTile extends StatelessWidget {
  const _TargetTile({required this.target});

  final TargetAvailability target;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final now = services.clock();
    final t = target;
    final down =
        t.status == Availability.noAccess ||
        t.status == Availability.unavailable;
    final reason = availabilityReason(t);
    final known = [
      availabilityKindText(context, t),
      if (t.origin == 'synced') l.availabilityOriginSynced, // l10n-ignore
      if (t.origin == 'auto') l.availabilityOriginAuto, // l10n-ignore
      if (t.syncChannel && services.sync.paired) l.availabilityChannelMark,
      // A folder of this device answers in no time: nothing to tell.
      if ((t.rttMs ?? 0) > 0 && t.status.isUp) l.availabilityRtt(t.rttMs!),
      l.availabilityLastOk(availabilityWhen(context, t.lastOk, now)),
    ].join(' · ');
    final row = SettingsTile(
      key: ValueKey('connection-status-target-${t.id}'),
      icon: Icons.dns_outlined,
      leading: _dot(t.status),
      title: targetName(l, t),
      value: availabilityWord(l, t.status),
      subtitle: [
        if (reason != null) availabilityReasonText(l, reason),
        known,
      ].join('\n'),
      subtitleLines: 4,
      sign: Icons.refresh_rounded,
      onTap: down ? null : () => services.availability.retry(t.id),
      // The button under it takes the focus, not the words.
      trailing: down ? const SizedBox.shrink() : null,
    );
    if (!down) return row;
    final fix = availabilityFix(t);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.fromLTRB(50, 4, 12, 14),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: KButton(
              key: ValueKey('availability-fix-${t.id}'),
              label: availabilityFixLabel(l, fix),
              icon: switch (fix) {
                AvailabilityFix.retry => Icons.refresh_rounded,
                AvailabilityFix.password => Icons.key_outlined,
                AvailabilityFix.address => Icons.edit_location_alt_outlined,
              },
              onPressed: () => unawaited(runAvailabilityFix(context, t)),
            ),
          ),
        ),
      ],
    );
  }
}

/// A sync channel: its name and when it worked last, what waits for it
/// while it cannot be used.
class _ChannelTile extends StatelessWidget {
  const _ChannelTile({required this.channel});

  final SyncChannelState channel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final c = channel;
    return SettingsTile(
      key: ValueKey('connection-status-channel-${c.target.id}'),
      icon: Icons.sync,
      leading: _dot(c.target.status),
      title: targetName(l, c.target),
      value: availabilityWhen(
        context,
        c.lastSync,
        Services.of(context).clock(),
      ),
      subtitle: c.paused ? l.availabilityChannelWaiting(c.pending) : null,
    );
  }
}

/// One change of a status: whose, when, from what to what. A row, so the
/// remote of a TV scrolls through them.
class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.transition});

  final AvailabilityTransition transition;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final h = transition;
    final services = Services.of(context);
    final target = services.availability.targets
        .where((t) => t.id == h.targetId)
        .firstOrNull;
    return SettingsTile(
      icon: Icons.history,
      leading: _dot(h.to),
      title: target == null ? l.placeName(h.name) : targetName(l, target),
      value: availabilityTime(context, h.at, services.clock()),
      subtitle: [
        l.availabilityHistoryLine(
          availabilityWord(l, h.from),
          availabilityWord(l, h.to),
        ),
        if (h.passive) l.availabilityPassive,
      ].join(' · '),
      subtitleLines: 2,
    );
  }
}

/// Settings (advanced) → «Подключения»: the servers that are not sources
/// (the own server, a hub) with their status, and the way to «Состояние
/// подключений».
class ConnectionSettingsSection extends StatelessWidget {
  const ConnectionSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final availability = Services.of(context).availability;
    return ListenableBuilder(
      listenable: availability,
      builder: (context, _) {
        final servers = [
          for (final t in availability.targets)
            if (t.sourceId == null && !t.isPeer) t,
        ];
        return SettingsSection(
          key: const ValueKey('settings-section-connections'),
          icon: Icons.network_check,
          title: l.availabilitySettingsTitle,
          children: [
            for (final t in servers)
              SettingsExtra(
                words: [targetName(l, t)],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: AvailabilityStatusRow(target: t),
                ),
              ),
            SettingsTile(
              key: const ValueKey('settings-connection-status'),
              icon: Icons.monitor_heart_outlined,
              title: l.availabilitySettingsTile,
              subtitle: l.availabilitySettingsTileSubtitle,
              onTap: () => unawaited(openConnectionStatus(context)),
            ),
          ],
        );
      },
    );
  }
}
