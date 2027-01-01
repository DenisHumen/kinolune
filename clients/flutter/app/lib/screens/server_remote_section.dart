// SPDX-License-Identifier: MPL-2.0
//
// «Настройки → Сервер → <сервер> → Дополнительно» and the same row of the
// setup page (SRV-013, ADR-0225; SRV-029, ADR-0262): the switch (on by
// default), how to connect outside the home (by itself, no relay with the
// server's own address, the server's built-in relay, the user's own relay,
// Kinolune+) and a plain status line: at home, directly, through a relay
// with its quality cap, or why it cannot work. For the owner the same
// answers go to the server too; what its config file says is shown and
// stays. Opening the section at home lets the app remember the server's
// node id and relay.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../plus/plus_availability.dart';
import '../plus/plus_store.dart';
import '../services/app_services.dart';
import '../sources/plus_relay.dart' show relayRuns;
import '../sources/remote_access.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/kinolune_plus.dart';
import '../sync/device_sync.dart';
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
    RemoteProblem.plusInactive =>
      plusRelayRuns ? l.serverRemoteProblemPlus : l.serverRemoteProblemPlusSoon,
    RemoteProblem.waiting =>
      plusRelayRuns
          ? l.serverRemoteProblemWaiting
          : l.serverRemoteProblemNotReady,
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
  RemoteRelay.automatic => l.serverRemoteRelayAuto,
  RemoteRelay.none => l.serverRemoteRelayNone,
  RemoteRelay.builtin => l.serverRemoteRelayBuiltin,
  RemoteRelay.custom => l.serverRemoteRelayCustom,
  RemoteRelay.plus => l.serverRemoteRelayPlus,
};

/// Whether our relay runs: the backend's own answer first, then the signed
/// remote config (SRV-029).
bool get plusRelayRuns => relayRuns.value ?? plusAvailability.relayOn;

/// «Дополнительно»: everything about the way to the server that nobody has
/// to choose, closed (SRV-029).
class ServerMore extends StatelessWidget {
  const ServerMore({
    super.key,
    required this.link,
    required this.sourceId,
    this.open = false,
  });

  final RemoteAccessLink link;
  final String sourceId;

  /// Open from the start: the person came to change it.
  final bool open;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormMore(
      rowKey: const ValueKey('server-more'),
      title: l.serverMore,
      detail: l.serverMoreDetail,
      open: open,
      children: [
        // Its rows are inset for a card; here their text lines up with the
        // rest of the page.
        FormOutset(
          child: ServerRemoteSection(link: link, sourceId: sourceId),
        ),
        ServerFamilySwitch(link: link, sourceId: sourceId),
      ],
    );
  }
}

/// The names of the person's other devices, for a sentence.
String otherDeviceNames(DeviceSync sync) => [
  for (final d in sync.available ? sync.devices() : const <SyncDevice>[])
    if (!d.thisDevice && d.kind != SyncDeviceKind.server) d.name,
].join(', ');

/// Whether the other devices of the family use the server without the
/// password (SRV-029). Nothing where the server or the family has no such
/// thing; read only where this device did not sign in with the password.
class ServerFamilySwitch extends StatefulWidget {
  const ServerFamilySwitch({
    super.key,
    required this.link,
    required this.sourceId,
  });

  final RemoteAccessLink link;
  final String sourceId;

  @override
  State<ServerFamilySwitch> createState() => _ServerFamilySwitchState();
}

class _ServerFamilySwitchState extends State<ServerFamilySwitch> {
  FamilyAccess? _family;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final family = await widget.link.family(widget.sourceId);
    if (mounted) setState(() => _family = family);
  }

  Future<void> _set(bool on) async {
    if (_busy) return;
    _busy = true;
    setState(() => _error = null);
    try {
      if (on) {
        await widget.link.letFamilyIn(widget.sourceId);
      } else {
        await widget.link.keepFamilyOut(widget.sourceId);
      }
      await _load();
    } catch (e) {
      debugPrint('Access of the other devices not changed: $e');
      if (mounted) {
        setState(() => _error = context.l10n.serverSetupErrorNetwork);
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final family = _family;
    if (family == null) return const SizedBox.shrink();
    final l = context.l10n;
    final names = switch (Services.maybeOf(context)) {
      final s? => otherDeviceNames(s.sync),
      null => '',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 14),
        FormSwitch(
          key: const ValueKey('server-family-switch'),
          title: l.serverFamilyTitle,
          detail: names.isEmpty
              ? l.serverFamilyDetail
              : l.serverFamilyDetailNames(names),
          value: family.allowed,
          onChanged: family.canChange ? _set : null,
        ),
        if (!family.canChange) FormNote(l.serverFamilyPassword),
        if (_error case final e?) FormTrouble(child: CalmErrorText(e)),
      ],
    );
  }
}

/// The answer about the other devices was given for server [sourceId].
String familyAskedKey(String sourceId) => 'server_family_asked_$sourceId';

/// Asks once whether the person's other devices may use server [sourceId]
/// without the password: after a sign-in with the password where they may
/// not. Never silently: a new password on the server may be there to keep a
/// lost device out.
Future<void> askFamilyIn(BuildContext context, String sourceId) async {
  final services = Services.read(context);
  final link = services.remoteAccess;
  final names = otherDeviceNames(services.sync);
  if (link == null || names.isEmpty) return;
  final family = await link.family(sourceId);
  if (family == null || family.allowed || !family.canChange) return;
  if (!context.mounted) return;
  final yes = await showKForm<bool>(
    context: context,
    maxWidth: 460,
    builder: (context) {
      final l = context.l10n;
      return FormWindow(
        key: const ValueKey('server-family-ask'),
        title: l.serverFamilyAsk,
        cancelKey: const ValueKey('server-family-no'),
        cancelLabel: l.serverFamilyAskNo,
        main: FormAction(
          key: const ValueKey('server-family-yes'),
          icon: Icons.devices_rounded,
          label: l.serverFamilyAskYes,
          onPressed: () => Navigator.pop(context, true),
        ),
        children: [
          Text(l.serverFamilyDetailNames(names)),
          const SizedBox(height: 10),
          FormNote(l.serverFamilyLost),
        ],
      );
    },
  );
  await services.preferences.write(familyAskedKey(sourceId), 'true');
  if (yes != true) return;
  try {
    await link.letFamilyIn(sourceId);
  } catch (e) {
    // The switch under «Дополнительно» does it later.
    debugPrint('The other devices not let in: $e');
  }
}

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

  /// What the server itself has, for its owner.
  ServerRemote? _server;

  /// [_server] was asked for.
  bool _asked = false;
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
    if (!mounted) return;
    final server = await widget.link.server(widget.sourceId);
    if (!mounted) return;
    setState(() {
      _server = server;
      _asked = true;
    });
  }

  /// What the person would have on again after switching it off: the
  /// default, unless they had a way of their own.
  RemoteRelay _whenOn(RemoteAccessState s) =>
      s.relay == RemoteRelay.plus ||
          (s.relay == RemoteRelay.none && s.direct == null)
      ? RemoteRelay.automatic
      : s.relay;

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

  /// «Check» asks about what the fields say: an address typed and not saved
  /// yet is saved first (that checks too), or the answer is about another one.
  Future<void> _checkTyped() {
    final s = _state;
    final typed =
        s != null &&
        (_direct.text.trim() != (s.direct ?? '') ||
            s.relay == RemoteRelay.custom &&
                _relayUrl.text.trim() != (s.relayUrl ?? ''));
    return typed ? _save() : _check();
  }

  Future<void> _save({bool? enabled, RemoteRelay? relay}) async {
    final s = _state;
    if (s == null) return;
    String? text(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    setState(() => _error = null);
    final way = relay ?? (enabled == true ? _whenOn(s) : s.choice);
    final relayUrl = text(_relayUrl);
    try {
      final saved = await widget.link.save(
        widget.sourceId,
        RemoteAccessSettings(
          enabled: enabled ?? s.enabled,
          relay: way,
          relayUrl: relayUrl,
          direct: text(_direct),
        ),
      );
      if (!mounted) return;
      _show(saved);
      // The owner's answer is the server's too: «off» means off for all.
      if (_server case final server?) {
        final custom = way == RemoteRelay.custom;
        final on = server.enabledInConfig ? null : enabled;
        final how =
            server.relayInConfig ||
                (custom ? relayUrl == null : relay == null && enabled != true)
            ? null
            : way;
        if (on != null || how != null) {
          final now = await widget.link.saveServer(
            widget.sourceId,
            enabled: on,
            relay: how,
            relayUrl: relayUrl,
          );
          if (!mounted) return;
          setState(() => _server = now ?? server);
        }
      }
      if (saved.enabled) unawaited(_check());
    } catch (e) {
      debugPrint('Remote access not saved: $e');
      if (!mounted) return;
      final l = context.l10n;
      setState(
        () => _error = switch (e) {
          SourceException(
            code: SourceErrorCode.unreachable || SourceErrorCode.timedOut,
          ) =>
            l.serverSetupErrorNetwork,
          _ => l.serverRemoteInvalid,
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      plusAvailability,
      plusEntitlements,
      relayRuns,
    ]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final s = _state;
    if (s == null) return const SizedBox.shrink();
    final server = _server;
    // Off for the person's devices, but not at the server: said, not hidden.
    final stillOn =
        !s.enabled &&
        !s.automatic &&
        !s.serverOff &&
        _asked &&
        (server == null || server.enabled && !server.enabledInConfig);
    final relays = [
      RemoteRelay.automatic,
      RemoteRelay.none,
      if (server == null ||
          server.builtinAvailable ||
          s.choice == RemoteRelay.builtin)
        RemoteRelay.builtin,
      RemoteRelay.custom,
      // «Automatic» already is Kinolune+ where the server has no relay of
      // its own; by name it is a choice once it is on sale, for a user who
      // has it (SUB-035), or when it was chosen.
      if (kinolunePlusLaunched ||
          kinolunePlusAllows('remote_relay') ||
          s.choice == RemoteRelay.plus)
        RemoteRelay.plus,
    ];
    return Column(
      key: const ValueKey('server-remote'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
        if (stillOn)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Semantics(
              liveRegion: true,
              child: FormNote(
                l.serverRemoteStillOn,
                key: const ValueKey('server-remote-still-on'),
                icon: Icons.info_outline_rounded,
              ),
            ),
          ),
        if (server != null && server.enabled && server.plusUsers.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FormNote(
              l.serverRemotePlusUsers(server.plusUsers.join(', ')),
              key: const ValueKey('server-remote-plus-users'),
              icon: Icons.info_outline_rounded,
            ),
          ),
        if (server != null && (server.enabledInConfig || server.relayInConfig))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FormNote(
              l.serverRemoteFromConfig,
              key: const ValueKey('server-remote-config'),
              icon: Icons.lock_outline_rounded,
            ),
          ),
        if (s.enabled) ...[
          SettingsChoiceTile<RemoteRelay>(
            key: const ValueKey('server-remote-relay'),
            icon: Icons.alt_route_rounded,
            title: l.serverRemoteRelay,
            hint: l.serverRemoteRelayHint,
            value: s.choice,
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
                if (s.relay == RemoteRelay.plus)
                  FormNote(
                    l.serverRemotePrivacy,
                    key: const ValueKey('server-remote-privacy'),
                  ),
                KField(
                  fieldKey: const ValueKey('server-remote-direct'),
                  label: l.serverRemoteDirect,
                  help: l.serverRemoteDirectHint,
                  controller: _direct,
                  keyboardType: TextInputType.url,
                  onSubmitted: (_) => _save(),
                ),
                if (server != null &&
                    !server.internetClients &&
                    s.direct != null)
                  FormNote(
                    l.serverRemoteDirectLan,
                    key: const ValueKey('server-remote-direct-lan'),
                    icon: Icons.info_outline_rounded,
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
                      onPressed: _checking ? null : _checkTyped,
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
