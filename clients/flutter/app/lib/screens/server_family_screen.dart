// SPDX-License-Identifier: MPL-2.0
//
// «Настройки → Сервер → Объединить серверы» (SRV-025): the user picks two
// or more of their Kinolune servers, the app gives them one family key
// over the owner's pinned TLS session of each (the key a picked server's
// family already has, else a new one) and names the others as peers. The
// family is then shown with the state of each member; removing a member
// gives the others a new key (rotation) and takes it out if it answers.
//
// The owner's session is the source's own when the source signed in as
// the owner; otherwise the owner's password is asked once per server and
// the session lives only in this screen.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_family.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../widgets/device_art.dart';
import '../widgets/device_tile.dart';
import '../widgets/form_window.dart';
import '../widgets/k_overlays.dart' show globalBoxOf;
import '../widgets/long_press_menu.dart';
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart';

class ServerFamilyScreen extends StatefulWidget {
  const ServerFamilyScreen({super.key});

  @override
  State<ServerFamilyScreen> createState() => _ServerFamilyScreenState();
}

class _Row {
  _Row(this.server);

  final FamilyServer server;
  FamilyAdmin? admin;
  FamilyStatus? status;

  /// Did not answer when asked.
  bool unreachable = false;
}

class _ServerFamilyScreenState extends State<ServerFamilyScreen> {
  late final ServerFamily _family;
  final _rows = <String, _Row>{};
  final _picked = <String>{};
  final _signedIn = <FamilyAdmin>[];
  bool _busy = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final services = Services.of(context);
    // Opened without the server client (a build without the core): the
    // «needs two servers» note instead of an exception.
    final family = services.serverFamily;
    if (family == null) return;
    _family = family;
    final known = {for (final s in _family.servers) s.sourceId: s};
    for (final s in services.managedSources) {
      if (s.type != SourceType.kinolune) continue;
      _rows[s.id] = _Row(
        known[s.id] ??
            FamilyServer(
              sourceId: s.id,
              name: s.name,
              address: s.address,
              state: FamilyServerState.online,
            ),
      );
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final a in _signedIn) {
      a.close();
    }
    super.dispose();
  }

  Future<void> _load() async {
    await Future.wait([for (final r in _rows.values) _loadRow(r)]);
    if (mounted) setState(() {});
  }

  Future<void> _loadRow(_Row r) async {
    try {
      r.admin ??= await _family.link.admin(r.server.sourceId);
      r.status = await r.admin!.status();
      r.unreachable = false;
    } on FamilyException catch (e) {
      // Not the owner: the status is asked again after the sign-in.
      r.unreachable = e.code != 'forbidden' && e.code != 'unauthorized';
    } catch (_) {
      r.unreachable = true;
    }
  }

  /// The owner's session of [r]: the source's, or one signed in with the
  /// owner's password now. Null when the user gave up.
  Future<FamilyAdmin?> _owner(_Row r) async {
    final admin = r.admin;
    if (admin != null) {
      try {
        r.status = await admin.status();
        return admin;
      } on FamilyException catch (e) {
        if (e.code != 'forbidden' && e.code != 'unauthorized') rethrow;
      }
    }
    if (!mounted) return null;
    final signed = await showKForm<FamilyAdmin>(
      context: context,
      maxWidth: 460,
      builder: (_) => _OwnerDialog(family: _family, server: r.server),
    );
    if (signed == null) return null;
    _signedIn.add(signed);
    r.admin = signed;
    r.status = await signed.status();
    return signed;
  }

  void _say(String text) => ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _merge() async {
    final l = context.l10n;
    // Servers that are one family already bring it along: the picked ones
    // join them.
    final rows = {..._joined, for (final id in _picked) _rows[id]!}.toList();
    setState(() => _busy = true);
    _Row? failed;
    try {
      final admins = <_Row, FamilyAdmin>{};
      for (final r in rows) {
        failed = r;
        final a = await _owner(r);
        if (a == null) return;
        admins[r] = a;
      }
      // A picked server already in a family set from an app brings its
      // key: the others join that family.
      String? key;
      for (final r in rows) {
        if (r.status?.managed == FamilyManaged.api) {
          failed = r;
          key = await admins[r]!.key();
          if (key != null) break;
        }
      }
      key ??= _family.link.newKey();
      for (final r in rows) {
        failed = r;
        await admins[r]!.join(key, [
          for (final o in rows)
            if (o != r) o.server.peerAddress,
        ]);
      }
      failed = null;
      await _load();
      await _family.refreshAll();
      if (mounted) {
        _picked.clear();
        _say(l.familyMerged);
      }
    } catch (_) {
      if (mounted && failed != null) _say(l.familyFailed(failed.server.name));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Members of the family shown: the family of the first server that is
  /// in one set from an app.
  String? get _familyId {
    for (final r in _rows.values) {
      final id = r.status?.familyId;
      if (id != null) return id;
    }
    return null;
  }

  List<_Row> get _members => [
    for (final r in _rows.values)
      if (_familyId != null && r.status?.familyId == _familyId) r,
  ];

  /// The members the app may give a key to.
  List<_Row> get _joined => [
    for (final r in _members)
      if (r.status?.managed == FamilyManaged.api) r,
  ];

  /// Whether another member reports [r] as linked.
  bool _connected(_Row r) {
    final id = r.status?.serverId;
    if (id == null) return false;
    return _members.any(
      (o) =>
          o != r &&
          (o.status?.members ?? const []).any(
            (m) => m.serverId == id && m.connected,
          ),
    );
  }

  /// What the other members say about [id]: the worst of it.
  FamilyMemberState? _heard(String? id) {
    FamilyMemberState? out;
    for (final r in _members) {
      for (final m in r.status?.members ?? const <FamilyMemberState>[]) {
        if (id == null || m.serverId != id) continue;
        if (out == null || _badness(m) > _badness(out)) out = m;
      }
    }
    return out;
  }

  static int _badness(FamilyMemberState m) => m.needsUpdate != null
      ? 4
      : m.silentSince != null
      ? 3
      : m.clockDiverged
      ? 2
      : (m.lagOps ?? 0) > 0
      ? 1
      : 0;

  /// What is wrong with a member, null when nothing is.
  String? _trouble(AppLocalizations l, FamilyMemberState? m) {
    if (m == null) return null;
    final silent = m.silentSince;
    return switch (m) {
      // «This» is the server that was asked: its own row says it.
      _ when m.needsUpdate == FamilyNeedsUpdate.member => l.familyNeedsUpdate,
      _ when silent != null => l.familySilentSince(
        DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag())
            .format(silent),
      ),
      _ when m.clockDiverged => l.familyClockDiverged,
      _ when (m.lagOps ?? 0) > 0 => l.familyLag(m.lagOps!),
      _ => null,
    };
  }

  /// A server asked by itself, and one of the others is too new for it.
  bool _outdated(_Row r) => (r.status?.members ?? const []).any(
    (m) => m.needsUpdate == FamilyNeedsUpdate.asked,
  );

  /// Members of the family that are not among the servers of the app.
  List<FamilyMemberState> get _strangers {
    final known = {for (final r in _rows.values) ?r.status?.serverId};
    // Not answering now: its id is not known here.
    final offline = {
      for (final r in _rows.values)
        if (r.status == null) ...[r.server.peerAddress, r.server.name],
    };
    final ids = {
      for (final r in _members)
        for (final m in r.status?.members ?? const <FamilyMemberState>[])
          if (m.serverId != null &&
              !known.contains(m.serverId) &&
              !offline.contains(m.address) &&
              !offline.contains(m.name))
            m.serverId!,
    };
    return [for (final id in ids) _heard(id)!];
  }

  bool _strangerConnected(String id) => _members.any(
    (r) => (r.status?.members ?? const []).any(
      (m) => m.serverId == id && m.connected,
    ),
  );

  /// Takes a server the app does not have off the member list.
  Future<void> _forget(FamilyMemberState gone) async {
    final l = context.l10n;
    final name = gone.name ?? l.familyServerUnnamed;
    final ok = await confirmDestructive(
      context,
      title: name,
      message: l.familyForgetConfirm(name),
      confirmLabel: l.familyForget,
      confirmKey: const ValueKey('family-forget-confirm'),
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    // One of them is enough: the list reaches the rest from it.
    var done = false;
    for (final r in _members) {
      try {
        await r.admin?.removeMember(gone.serverId!);
        done = done || r.admin != null;
      } catch (_) {}
    }
    await _load();
    if (!mounted) return;
    if (!done) _say(l.familyFailed(name));
    setState(() => _busy = false);
  }

  Future<void> _remove(_Row gone) async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: gone.server.name,
      message: l.familyRemoveConfirm(gone.server.name),
      confirmLabel: l.familyRemove,
      confirmKey: const ValueKey('family-remove-confirm'),
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final stay = [
      for (final r in _members)
        if (r != gone) r,
    ];
    _Row? failed;
    try {
      // Rotation: the members that stay get a new key.
      final key = _family.link.newKey();
      for (final r in stay) {
        failed = r;
        final a = await _owner(r);
        if (a == null) return;
        await a.join(key, [
          for (final o in stay)
            if (o != r) o.server.peerAddress,
        ]);
      }
      failed = null;
      // The removed one leaves too if it answers; with the old key alone
      // it is out anyway.
      try {
        final a = gone.admin;
        if (a != null) await a.leave();
      } catch (_) {}
      await _load();
      await _family.refreshAll();
      if (mounted) _say(l.familyRemoved);
    } catch (_) {
      if (mounted && failed != null) _say(l.familyFailed(failed.server.name));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _stateOf(AppLocalizations l, _Row r) {
    if (r.unreachable || r.server.state == FamilyServerState.offline) {
      return l.familyOffline;
    }
    final s = r.status;
    if (s == null) return r.server.address;
    if (s.managed == FamilyManaged.config) return l.familyFromConfig;
    if (s.familyId == null) return l.familyNotInFamily;
    if (s.familyId != _familyId) return l.familyOtherFamily;
    return _connected(r) ? l.familyConnected : l.familyNotConnected;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final rows = _rows.values.toList();
    final members = _members;
    final joined = _joined;
    final rest = [
      for (final r in rows)
        if (!members.contains(r)) r,
    ];
    // Some of the family do not hear each other: they can be linked again.
    final lost =
        joined.length > 1 && joined.any((r) => _answers(r) && !_connected(r));
    Widget inset(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: child,
    );
    return WorkPage(
      title: l.settingsServerFamily,
      under: Text(l.familyIntro, style: rowDetailStyle(context)),
      measure: 860,
      scrollKey: const ValueKey('family-screen'),
      slivers: [
        SliverList.list(
          children: [
            if (rows.length < 2)
              WorkEmpty(
                key: const ValueKey('family-need-two'),
                picture: const DevicePath(
                  maxWidth: 280,
                  from: DeviceArt(kind: SyncDeviceKind.server, height: 92),
                  to: DeviceArt(
                    kind: SyncDeviceKind.server,
                    height: 92,
                    lit: false,
                  ),
                  state: PathState.idle,
                ),
                title: l.familyNeedTwo,
                action: workWayOut(context),
              )
            else ...[
              if (members.isNotEmpty) ...[
                inset(
                  Text(
                    l.familyJoinedTitle,
                    key: const ValueKey('family-joined'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                SizedBox(height: d.isTv ? 4 : 10),
                _Joined(
                  tiles: [
                    for (final (i, r) in members.indexed)
                      (_memberTile(r, autofocus: i == 0), _connected(r)),
                    for (final m in _strangers)
                      (_strangerTile(m), _strangerConnected(m.serverId!)),
                  ],
                ),
                if (rest.isNotEmpty) SizedBox(height: d.isTv ? 18 : 30),
              ],
              if (rest.isNotEmpty) ...[
                inset(
                  Text(
                    joined.isEmpty ? l.familyPickHint : l.familyAddHint,
                    key: const ValueKey('family-pick-hint'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                SizedBox(height: d.isTv ? 4 : 10),
                FocusTraversalGroup(
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    runSpacing: 8,
                    children: [
                      for (final (i, r) in rest.indexed)
                        _pickTile(r, autofocus: i == 0 && members.isEmpty),
                    ],
                  ),
                ),
              ],
              // Nothing to add and all of them linked: nothing to press.
              if (rest.isNotEmpty || lost) ...[
                SizedBox(height: d.isTv ? 14 : 22),
                Center(
                  child: FormAction(
                    key: const ValueKey('family-merge'),
                    icon: Icons.merge_type_rounded,
                    label: _busy
                        ? l.familyMerging
                        : joined.isEmpty
                        ? l.familyMerge
                        : _picked.isEmpty && lost
                        ? l.familyAgain
                        : l.familyAdd,
                    busy: _busy,
                    onPressed:
                        _picked.length + joined.length < 2 ||
                            (_picked.isEmpty && !lost)
                        ? null
                        : _merge,
                  ),
                ),
              ],
            ],
          ],
        ),
      ],
    );
  }

  static double _tileWidth(BuildContext context) =>
      (KDensity.of(context).isCompact(context) ? 132.0 : 156.0) *
      MediaQuery.textScalerOf(context).scale(10) /
      10;

  bool _answers(_Row r) =>
      !r.unreachable && r.server.state != FamilyServerState.offline;

  /// A server of the family: what can be done with it is in its menu.
  Widget _memberTile(_Row r, {bool autofocus = false}) {
    final l = context.l10n;
    final trouble = _outdated(r)
        ? l.familyNeedsUpdate
        : _trouble(l, _heard(r.status?.serverId));
    final id = r.server.sourceId;
    return SizedBox(
      width: _tileWidth(context),
      child: DeviceTile(
        key: ValueKey('family-member-$id'),
        autofocus: autofocus,
        name: r.server.name,
        status: [_stateOf(l, r), ?trouble].join(' · '),
        statusKey: ValueKey('family-state-$id'),
        statusColor: trouble == null ? null : KColors.statusWarning,
        menu: true,
        onPress: _busy || r.status?.managed != FamilyManaged.api
            ? null
            : (at) => unawaited(
                _menu(
                  at,
                  name: r.server.name,
                  key: ValueKey('family-remove-$id'),
                  icon: Icons.link_off_rounded,
                  label: l.familyRemove,
                  act: () => _remove(r),
                ),
              ),
        art: (context, focus) => DeviceArt(
          kind: SyncDeviceKind.server,
          height: KDensity.of(context).isTv ? 92 : 104,
          lit: _answers(r),
          busy: _busy,
          focus: focus,
        ),
      ),
    );
  }

  /// A member that is not among the servers of the app.
  Widget _strangerTile(FamilyMemberState m) {
    final l = context.l10n;
    final linked = _strangerConnected(m.serverId!);
    final trouble = _trouble(l, m);
    final name = m.name ?? m.address ?? l.familyServerUnnamed;
    return SizedBox(
      width: _tileWidth(context),
      child: DeviceTile(
        key: ValueKey('family-other-${m.serverId}'),
        name: name,
        status: [
          linked ? l.familyConnected : l.familyNotConnected,
          ?trouble,
        ].join(' · '),
        menu: true,
        // One that is connected would come back at once.
        onPress: _busy || linked
            ? null
            : (at) => unawaited(
                _menu(
                  at,
                  name: name,
                  key: ValueKey('family-forget-${m.serverId}'),
                  icon: Icons.delete_outline_rounded,
                  label: l.familyForget,
                  act: () => _forget(m),
                ),
              ),
        art: (context, focus) => DeviceArt(
          kind: SyncDeviceKind.server,
          height: KDensity.of(context).isTv ? 92 : 104,
          lit: linked,
          focus: focus,
        ),
      ),
    );
  }

  /// A server to choose: a tick on it when it is.
  Widget _pickTile(_Row r, {required bool autofocus}) {
    final l = context.l10n;
    final id = r.server.sourceId;
    final picked = _picked.contains(id);
    final can = !_busy && r.status?.managed != FamilyManaged.config;
    return SizedBox(
      width: _tileWidth(context),
      child: Semantics(
        enabled: can,
        child: DeviceTile(
          key: ValueKey('family-pick-$id'),
          autofocus: autofocus,
          name: r.server.name,
          status: _stateOf(l, r),
          statusKey: ValueKey('family-state-$id'),
          toggled: picked,
          dim: !can && !_busy,
          onPress: !can
              ? null
              : (_) => setState(
                  () => picked ? _picked.remove(id) : _picked.add(id),
                ),
          art: (context, focus) => DeviceArt(
            kind: SyncDeviceKind.server,
            height: KDensity.of(context).isTv ? 92 : 104,
            lit: _answers(r),
            busy: _busy && picked,
            icon: picked ? Icons.check_rounded : null,
            focus: focus,
          ),
        ),
      ),
    );
  }

  Future<void> _menu(
    BuildContext at, {
    required String name,
    required Key key,
    required IconData icon,
    required String label,
    required Future<void> Function() act,
  }) async {
    final go = await showLongPressMenu<bool>(
      context,
      label: name,
      anchor: globalBoxOf(at),
      sectionTitles: [name],
      sections: [
        [
          LongPressMenuAction(
            value: true,
            key: key,
            icon: icon,
            label: label,
            destructive: true,
          ),
        ],
      ],
    );
    if (go == true && mounted) await act();
  }
}

/// The servers of a family side by side, a line of light from one to the
/// next: whole while they hear each other, broken where one is lost. As
/// many in a row as fit.
class _Joined extends StatelessWidget {
  const _Joined({required this.tiles});

  /// The server and whether the others hear it.
  final List<(Widget, bool)> tiles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = _ServerFamilyScreenState._tileWidth(context);
      const line = 40.0;
      final fit = ((box.maxWidth + line) / (wide + line)).floor().clamp(1, 5);
      final art = KDensity.of(context).isTv ? 92.0 : 104.0;
      return FocusTraversalGroup(
        child: Column(
          children: [
            for (var at = 0; at < tiles.length; at += fit)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = at; i < tiles.length && i < at + fit; i++) ...[
                    if (i > at)
                      Padding(
                        // At the middle of the drawn boxes.
                        padding: EdgeInsets.only(top: 16 + art * .67 - 14),
                        // From one box to the next, over the air of the tiles.
                        child: SizedBox(
                          width: line,
                          height: 28,
                          child: OverflowBox(
                            minWidth: 0,
                            maxWidth: line + wide - art * .94 - 24,
                            child: PathLine(
                              state: tiles[i].$2 && tiles[i - 1].$2
                                  ? PathState.open
                                  : PathState.broken,
                            ),
                          ),
                        ),
                      ),
                    tiles[i].$1,
                  ],
                ],
              ),
          ],
        ),
      );
    },
  );
}

class _OwnerDialog extends StatefulWidget {
  const _OwnerDialog({required this.family, required this.server});

  final ServerFamily family;
  final FamilyServer server;

  @override
  State<_OwnerDialog> createState() => _OwnerDialogState();
}

class _OwnerDialogState extends State<_OwnerDialog> {
  final _name = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _failed = false;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final admin = await widget.family.link.signIn(
        widget.server,
        user: _name.text.trim(),
        password: _password.text,
      );
      if (mounted) Navigator.of(context).pop(admin);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('family-owner'),
      title: l.familyOwnerTitle(widget.server.name),
      lead: l.familyOwnerBody,
      locked: _busy,
      main: FormAction(
        key: const ValueKey('family-owner-sign-in'),
        icon: Icons.login_rounded,
        label: l.familySignIn,
        busy: _busy,
        onPressed: _signIn,
      ),
      children: [
        KField(
          fieldKey: const ValueKey('family-owner-name'),
          label: l.familyOwnerName,
          controller: _name,
          autofocus: true,
          textInputAction: TextInputAction.next,
        ),
        KField(
          fieldKey: const ValueKey('family-owner-password'),
          label: l.familyOwnerPassword,
          controller: _password,
          secret: true,
          textInputAction: TextInputAction.done,
          error: _failed ? l.familyFailed(widget.server.name) : null,
          gap: 4,
          onSubmitted: (_) => _signIn(),
        ),
      ],
    );
  }
}
