// SPDX-License-Identifier: MPL-2.0
//
// «Настройки → Сервер → <сервер> → Удалённый доступ» (SRV-013, ADR-0225):
// the switch (off by default), how to connect outside the home (no relay
// with the server's direct address, the server's built-in relay, the
// user's own relay, Kinolune+ while it is shown) and a plain status line:
// at home, directly, through a relay with its quality cap, or why it
// cannot work. Opening the section at home lets the app remember the
// server's node id and relay.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../plus/plus_availability.dart';
import '../plus/plus_store.dart';
import '../sources/remote_access.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/kinolune_plus.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../widgets/device_art.dart';
import '../widgets/form_window.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/calm_error.dart';

/// The status line of [s].
String remoteAccessStatusText(AppLocalizations l, RemoteAccessState s) {
  if (!s.enabled) return l.serverRemoteStatusOff;
  final mbps = ((s.maxBitrateKbps ?? 4000) / 1000).round();
  switch (s.route) {
    case RemoteRoute.lan:
      return l.serverRemoteStatusLan;
    case RemoteRoute.direct:
      return l.serverRemoteStatusDirect;
    case RemoteRoute.relay || RemoteRoute.ourRelay:
      return s.relayed
          ? l.serverRemoteStatusRelay(mbps)
          : l.serverRemoteStatusPunched;
    case null:
      break;
  }
  return switch (s.problem) {
    null || RemoteProblem.off => l.serverRemoteStatusOn,
    RemoteProblem.notLearned => l.serverRemoteProblemNotLearned,
    RemoteProblem.serverOff => l.serverRemoteProblemServerOff,
    RemoteProblem.noPath => l.serverRemoteProblemNoPath,
    RemoteProblem.noServerRelay => l.serverRemoteProblemNoServerRelay,
    RemoteProblem.plusInactive => l.serverRemoteProblemPlus,
    RemoteProblem.relayLimitReached => relayReasonText(
      l,
      RelayRefusalReason.limitReached,
    ),
    RemoteProblem.relayFull => relayReasonText(l, RelayRefusalReason.full),
    RemoteProblem.noTunnel => l.serverRemoteProblemNoTunnel,
    RemoteProblem.unreachable => l.serverRemoteProblemUnreachable,
  };
}

/// The label of relay choice [r].
String remoteRelayLabel(AppLocalizations l, RemoteRelay r) => switch (r) {
  RemoteRelay.none => l.serverRemoteRelayNone,
  RemoteRelay.builtin => l.serverRemoteRelayBuiltin,
  RemoteRelay.custom => l.serverRemoteRelayCustom,
  RemoteRelay.plus => l.serverRemoteRelayPlus,
};

/// Remote access of the server of source [sourceId].
class ServerRemoteSection extends StatefulWidget {
  const ServerRemoteSection({
    super.key,
    required this.link,
    required this.sourceId,
  });

  final RemoteAccessLink link;
  final String sourceId;

  @override
  State<ServerRemoteSection> createState() => _ServerRemoteSectionState();
}

class _ServerRemoteSectionState extends State<ServerRemoteSection> {
  RemoteAccessState? _state;
  bool _checking = false;
  String? _error;
  final _relayUrl = TextEditingController();
  final _direct = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _relayUrl.dispose();
    _direct.dispose();
    super.dispose();
  }

  void _show(RemoteAccessState s) {
    _relayUrl.text = s.relayUrl ?? '';
    _direct.text = s.direct ?? '';
    setState(() => _state = s);
  }

  Future<void> _load() async {
    try {
      final s = await widget.link.state(widget.sourceId);
      if (!mounted) return;
      _show(s);
    } catch (e) {
      debugPrint('Remote access not read: $e');
      return;
    }
    // At home this remembers the server's node id and relay.
    await _check();
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final s = await widget.link.check(widget.sourceId);
      if (!mounted) return;
      if (s.detail case final d?) debugPrint('Remote access: $d');
      setState(() => _state = s);
    } catch (e) {
      debugPrint('Remote access not checked: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _save({bool? enabled, RemoteRelay? relay}) async {
    final s = _state;
    if (s == null) return;
    String? text(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    setState(() => _error = null);
    try {
      final saved = await widget.link.save(
        widget.sourceId,
        RemoteAccessSettings(
          enabled: enabled ?? s.enabled,
          relay: relay ?? s.relay,
          relayUrl: text(_relayUrl),
          direct: text(_direct),
        ),
      );
      if (!mounted) return;
      _show(saved);
      if (saved.enabled) unawaited(_check());
    } catch (e) {
      if (mounted) setState(() => _error = context.l10n.serverRemoteInvalid);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plusAvailability, plusEntitlements]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final s = _state;
    if (s == null) return const SizedBox.shrink();
    final relays = [
      RemoteRelay.none,
      RemoteRelay.builtin,
      RemoteRelay.custom,
      // Kinolune+ is hidden until it is on sale; a stored choice stays
      // shown, and so does the relay of a user who has Kinolune+ while
      // sales are stopped (SUB-035).
      if (kinolunePlusLaunched ||
          kinolunePlusAllows('remote_relay') ||
          s.relay == RemoteRelay.plus)
        RemoteRelay.plus,
    ];
    return Column(
      key: const ValueKey('server-remote'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 22),
        SettingsSwitchTile(
          key: const ValueKey('server-remote-switch'),
          icon: Icons.public_rounded,
          title: l.serverRemoteTitle,
          subtitle: l.serverRemoteSubtitle,
          value: s.enabled,
          onChanged: (on) => _save(enabled: on),
        ),
        // Home, and this device far from it: does the way work?
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DevicePath(
                    maxWidth: 520,
                    from: DeviceArt(
                      kind: SyncDeviceKind.server,
                      height: d.isTv ? 72 : 80,
                    ),
                    to: DeviceArt(
                      kind: SyncDeviceKind.phone,
                      height: d.isTv ? 72 : 80,
                      lit: s.enabled && s.route != null,
                    ),
                    state: !s.enabled
                        ? PathState.idle
                        : _checking
                        ? PathState.busy
                        : s.route != null
                        ? PathState.open
                        : s.problem == null || s.problem == RemoteProblem.off
                        ? PathState.idle
                        : PathState.broken,
                  ),
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    // The refusal of our relay may come after the check.
                    child: ValueListenableBuilder(
                      valueListenable: relayRefusal,
                      builder: (context, _, _) => Text(
                        remoteAccessStatusText(l, s),
                        key: const ValueKey('server-remote-status'),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (s.enabled) ...[
          SettingsChoiceTile<RemoteRelay>(
            key: const ValueKey('server-remote-relay'),
            icon: Icons.alt_route_rounded,
            title: l.serverRemoteRelay,
            hint: l.serverRemoteRelayHint,
            value: s.relay,
            options: relays,
            label: (r) => remoteRelayLabel(l, r),
            onChanged: (r) => _save(relay: r),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Not twice: the status above may say the same.
                if (s.relay == RemoteRelay.plus &&
                    (s.route != null || !_relayRefused.contains(s.problem)))
                  const _RelayRefusalLine(),
                if (s.relay == RemoteRelay.custom)
                  KField(
                    fieldKey: const ValueKey('server-remote-relay-url'),
                    label: l.serverRemoteRelayUrl,
                    hint: 'https://relay.example.org', // l10n-ignore
                    controller: _relayUrl,
                    keyboardType: TextInputType.url,
                    onSubmitted: (_) => _save(),
                  ),
                KField(
                  fieldKey: const ValueKey('server-remote-direct'),
                  label: l.serverRemoteDirect,
                  help: l.serverRemoteDirectHint,
                  controller: _direct,
                  keyboardType: TextInputType.url,
                  onSubmitted: (_) => _save(),
                ),
                if (_error case final e?)
                  FormTrouble(
                    child: CalmErrorText(
                      e,
                      textKey: const ValueKey('server-remote-error'),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    KButton(
                      key: const ValueKey('server-remote-save'),
                      icon: Icons.check_rounded,
                      label: l.commonSave,
                      onPressed: _save,
                    ),
                    KButton(
                      key: const ValueKey('server-remote-check'),
                      icon: Icons.network_check_rounded,
                      label: _checking
                          ? l.serverRemoteChecking
                          : l.serverRemoteCheck,
                      onPressed: _checking ? null : _check,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ] else if (_error case final e?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-remote-error'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}

const _relayRefused = {
  RemoteProblem.relayLimitReached,
  RemoteProblem.relayFull,
};

/// Under the choice of our relay while it is used up (BUG-349): also at
/// home, before the person leaves.
class _RelayRefusalLine extends StatelessWidget {
  const _RelayRefusalLine();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: relayRefusal,
    builder: (context, refusal, _) => refusal == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: CalmErrorText(
              relayRefusalText(context.l10n, refusal),
              textKey: const ValueKey('server-remote-relay-refused'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
  );
}
