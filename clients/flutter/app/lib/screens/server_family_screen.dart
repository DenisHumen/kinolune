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
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_family.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../widgets/device_art.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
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
    final rows = [for (final id in _picked) _rows[id]!];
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
              inset(
                Text(
                  l.familyPickHint,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              SizedBox(height: d.isTv ? 6 : 14),
              // The picked ones move together, a line of light between them
              // while they are being merged.
              FocusTraversalGroup(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  runSpacing: 8,
                  children: [
                    for (final (i, r) in rows.indexed)
                      _ServerPick(
                        key: ValueKey('family-pick-${r.server.sourceId}'),
                        autofocus: i == 0,
                        name: r.server.name,
                        state: _stateOf(l, r),
                        stateKey: ValueKey('family-state-${r.server.sourceId}'),
                        lit:
                            !r.unreachable &&
                            r.server.state != FamilyServerState.offline,
                        busy: _busy && _picked.contains(r.server.sourceId),
                        picked: _picked.contains(r.server.sourceId),
                        onChanged:
                            _busy || r.status?.managed == FamilyManaged.config
                            ? null
                            : (on) => setState(
                                () => on
                                    ? _picked.add(r.server.sourceId)
                                    : _picked.remove(r.server.sourceId),
                              ),
                      ),
                  ],
                ),
              ),
              SizedBox(height: d.isTv ? 12 : 22),
              Center(
                child: FormAction(
                  key: const ValueKey('family-merge'),
                  icon: Icons.merge_type_rounded,
                  label: _busy ? l.familyMerging : l.familyMerge,
                  busy: _busy,
                  onPressed: _picked.length < 2 ? null : _merge,
                ),
              ),
            ],
            if (members.isNotEmpty) ...[
              RowsHeading(l.familyMembers),
              for (final r in members)
                ThingRow(
                  key: ValueKey('family-member-${r.server.sourceId}'),
                  picture: ThingPicture(
                    icon: _connected(r)
                        ? Icons.link_rounded
                        : Icons.link_off_rounded,
                    tone: _connected(r) ? null : KColors.textTertiary,
                  ),
                  title: r.server.name,
                  detail: [
                    _stateOf(l, r),
                    ?(_outdated(r)
                        ? l.familyNeedsUpdate
                        : _trouble(l, _heard(r.status?.serverId))),
                  ].join(' · '),
                  actions: [
                    if (r.status?.managed == FamilyManaged.api)
                      RowButton(
                        key: ValueKey('family-remove-${r.server.sourceId}'),
                        icon: Icons.link_off_rounded,
                        label: l.familyRemove,
                        destructive: true,
                        onPressed: _busy ? null : () => _remove(r),
                      ),
                  ],
                ),
              for (final m in _strangers)
                ThingRow(
                  key: ValueKey('family-other-${m.serverId}'),
                  picture: ThingPicture(
                    icon: _strangerConnected(m.serverId!)
                        ? Icons.link_rounded
                        : Icons.link_off_rounded,
                    tone: _strangerConnected(m.serverId!)
                        ? null
                        : KColors.textTertiary,
                  ),
                  title: m.name ?? m.address ?? l.familyServerUnnamed,
                  detail: [
                    _strangerConnected(m.serverId!)
                        ? l.familyConnected
                        : l.familyNotConnected,
                    ?_trouble(l, m),
                  ].join(' · '),
                  actions: [
                    if (!_strangerConnected(m.serverId!))
                      RowButton(
                        key: ValueKey('family-forget-${m.serverId}'),
                        icon: Icons.delete_outline_rounded,
                        label: l.familyForget,
                        destructive: true,
                        onPressed: _busy ? null : () => _forget(m),
                      ),
                  ],
                ),
            ],
          ],
        ),
      ],
    );
  }
}

/// A server to pick for the family.
class _ServerPick extends StatelessWidget {
  const _ServerPick({
    super.key,
    required this.name,
    required this.state,
    required this.stateKey,
    required this.lit,
    required this.picked,
    required this.busy,
    required this.onChanged,
    this.autofocus = false,
  });

  final String name;
  final String state;
  final Key stateKey;
  final bool lit;
  final bool picked;
  final bool busy;
  final bool autofocus;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final large = MediaQuery.textScalerOf(context).scale(10) / 10;
    final motion = PaMotion.of(context);
    final change = onChanged;
    return AnimatedContainer(
      duration: motion.normal,
      curve: motion.emphasized,
      width: (picked ? 136 : 166) * large,
      child: Semantics(
        enabled: change != null,
        child: KFocusable(
          autofocus: autofocus,
          focusable: change != null,
          onActivate: change == null ? null : () => change(!picked),
          toggled: picked,
          radius: d.cardRadius,
          focusScale: 1.03,
          light: false,
          shadow: false,
          semanticLabel: '$name, $state',
          builder: (context, active) => AnimatedContainer(
            duration: motion.duration(KMotion.focus),
            padding: const EdgeInsets.fromLTRB(6, 14, 6, 12),
            decoration: BoxDecoration(
              color: KColors.overlay(active ? .08 : 0),
              borderRadius: BorderRadius.circular(d.cardRadius),
            ),
            child: ExcludeSemantics(
              child: Opacity(
                opacity: change == null && !busy ? .5 : 1,
                child: Column(
                  children: [
                    DeviceArt(
                      kind: SyncDeviceKind.server,
                      height: 104,
                      lit: lit,
                      busy: busy,
                      icon: picked ? Icons.check_rounded : null,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      name,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      state,
                      key: stateKey,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: rowDetailStyle(context),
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
