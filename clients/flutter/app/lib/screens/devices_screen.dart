// SPDX-License-Identifier: MPL-2.0
//
// Settings → Devices (UI-019): pair this device with the user's other
// devices by QR code or 6-digit code, see which are online, unpair. Paired
// devices sync progress, "Continue watching" and watched marks over the LAN.
// TWI-045: where Twitch is signed in, sign out on a chosen device or on all.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show CoreForgetScope;
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../branding.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import '../sources/source_manager.dart';
import '../sync/device_sync.dart';
import '../sync/family_join.dart';
import '../sync/new_device_setup.dart';
import '../theme/kinolune_theme.dart';
import '../twitch/twitch_auth_sync.dart';
import '../widgets/availability_status.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/qr_code.dart';
import 'new_device_screen.dart';
import 'qr_scan_screen.dart';
import '../widgets/k_overlays.dart';
import '../widgets/calm_error.dart';
import '../widgets/undo_snack.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, this.scanQr, this.twitchAuth});

  /// Opens the camera and returns a scanned code; tests replace it.
  final Future<String?> Function(BuildContext context)? scanQr;

  /// The family Twitch sign-in (TWI-045); defaults to the app's
  /// [twitchAuthSync].
  final TwitchAuthSync? twitchAuth;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  final _code = TextEditingController();
  final _codeFocus = FocusNode();

  /// The «join with a code» panel: «Подключить к семье» of the folder
  /// panel scrolls here (UI-064).
  final _joinPanel = GlobalKey();

  /// Bumped when this device may have joined a family: the folder panel
  /// tries again at once (UI-064).
  int _family = 0;
  SyncInvite? _invite;
  bool _busy = false;

  /// «Передать источники и пароли» with the code; shown when there are any.
  bool _share = true;
  bool _canShare = false;
  DeviceSync? _sync;
  StreamSubscription<SyncEvent>? _sub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync ??= Services.read(context).sync;
    if (_sub == null) {
      unawaited(
        hasShareableSources(Services.read(context).sourceManager).then((can) {
          if (mounted && can) setState(() => _canShare = true);
        }),
      );
    }
    _sub ??= _sync!.events.listen(_onEvent);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    // Leaving the screen closes an open invitation.
    if (_invite != null) unawaited(_sync?.cancelInvite());
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  /// UI-064: shows the ways to join the family and focuses the code.
  Future<void> _showJoin() async {
    final target = _joinPanel.currentContext;
    if (target == null) return;
    await Scrollable.ensureVisible(
      target,
      duration: PaMotion.of(context)
          .duration(const Duration(milliseconds: 250)),
      alignment: .1,
    );
    if (mounted) _codeFocus.requestFocus();
  }

  void _onEvent(SyncEvent e) {
    if (!mounted) return;
    final l = context.l10n;
    switch (e.kind) {
      case SyncEventKind.paired:
        _snack(l.devicesPaired(e.name ?? ''));
        setState(() {
          _invite = null;
          _family++;
        });
      case SyncEventKind.inviteClosed:
        setState(() => _invite = null);
      case SyncEventKind.pairingFailed:
        _snack(l.devicesPairingFailed);
      case SyncEventKind.devicesChanged:
        setState(() => _family++);
      case SyncEventKind.libraryChanged ||
          SyncEventKind.cloudPending ||
          SyncEventKind.playback ||
          SyncEventKind.takeover ||
          SyncEventKind.input ||
          SyncEventKind.music ||
          SyncEventKind.joinRequests ||
          SyncEventKind.uploads ||
          SyncEventKind.uploadCancel ||
          SyncEventKind.twitchWatch ||
          SyncEventKind.remote:
        break;
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  String _errorText(Object e) {
    final l = context.l10n;
    final code = e is SyncException ? e.code : SyncErrorCode.other;
    return switch (code) {
      SyncErrorCode.invalidCode => l.devicesErrorInvalidCode,
      SyncErrorCode.wrongCode => l.devicesErrorWrongCode,
      SyncErrorCode.expired => l.devicesErrorExpired,
      SyncErrorCode.notFound => l.devicesErrorNotFound,
      SyncErrorCode.alreadyPaired => l.devicesErrorAlreadyPaired,
      SyncErrorCode.refused => l.devicesErrorRefused,
      SyncErrorCode.unavailable => l.devicesUnavailable,
      SyncErrorCode.other => l.devicesErrorOther,
    };
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) _snack(_errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showCode() => _run(() async {
    final services = Services.read(context);
    if (_canShare && _share) await services.sync.shareSources();
    final invite = await services.sync.invite();
    if (mounted) setState(() => _invite = invite);
  });

  Future<void> _hideCode() async {
    setState(() => _invite = null);
    await Services.read(context).sync.cancelInvite();
  }

  Future<void> _join(String input) => _run(() async {
    final services = Services.read(context);
    final l = context.l10n;
    final host = await services.sync.join(input);
    _code.clear();
    if (mounted) {
      setState(() => _family++);
      _snack(l.devicesJoined(host.name));
    }
  });

  Future<void> _scan() async {
    final scan = widget.scanQr;
    final text = scan != null
        ? await scan(context)
        : await // Over the tab bar (BUG-157).
          Navigator.of(context, rootNavigator: true).push<String>(
            MaterialPageRoute(builder: (_) => const QrScanScreen()),
          );
    if (text == null || text.isEmpty || !mounted) return;
    // UI-046: the QR code of a new device asks to be set up, not to join.
    if (SetupCode.isSetupQr(text)) {
      await openSendSetup(context, request: text, scanQr: widget.scanQr);
      return;
    }
    await _join(text);
  }

  Future<void> _unpair(SyncDevice d) async {
    final l = context.l10n;
    final ok = await showKDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          d.thisDevice ? l.devicesLeaveTitle : l.devicesUnpairTitle(d.name),
        ),
        content: Text(
          d.thisDevice ? l.devicesLeaveBody : l.devicesUnpairBody(d.name),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(l.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(d.thisDevice ? l.devicesLeave : l.devicesUnpair),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _run(() => Services.read(context).sync.unpair(d.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final sync = services.sync;
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final devices = sync.devices();
    final me = devices.where((x) => x.thisDevice).firstOrNull;
    final others = devices.where((x) => !x.thisDevice).toList();
    final formFactor = FormFactorScope.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.only(bottom: d.bottomOf(context) + 90),
          children: [
            if (!d.isTv)
              Padding(
                padding: EdgeInsets.only(left: d.pageInsets.left - 8, top: 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: l.commonBack,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const BackButtonIcon(),
                  ),
                ),
              ),
            PageTitle(l.devicesTitle),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // UI-053: «Синхронизация через NAS на паузе…».
                      const SyncPausedPlate(),
                      if (!sync.available)
                        Text(
                          l.devicesUnavailable,
                          style: theme.textTheme.bodyMedium,
                        )
                      else ...[
                        // SYNC-015: join the user's devices in the LAN.
                        if (!sync.paired)
                          FamilyJoinOffer(
                            gapAfter: 20,
                            onJoined: () {
                              if (mounted) setState(() => _family++);
                            },
                          ),
                        _Panel(
                          title: l.devicesPairedTitle,
                          help: [
                            l.devicesSyncNote,
                            if (sync.fingerprint.isNotEmpty)
                              l.devicesFingerprint(sync.fingerprint),
                          ].join('\n\n'),
                          children: [
                            if (others.isEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Text(
                                  l.devicesNone,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            if (me != null && others.isNotEmpty)
                              _DeviceTile(
                                device: me,
                                onUnpair: _busy ? null : () => _unpair(me),
                              ),
                            for (final x in others)
                              _DeviceTile(
                                device: x,
                                onUnpair: _busy ? null : () => _unpair(x),
                              ),
                          ],
                        ),
                        // TWI-045: the Twitch sign-in of the family.
                        if (services.twitchVisible)
                          _TwitchSignInPanel(
                            auth: widget.twitchAuth ?? twitchAuthSync.value,
                            devices: devices,
                          ),
                        _Panel(
                          title: l.devicesAddTitle,
                          help:
                              '${l.devicesAddBody}\n\n'
                              '${l.newDeviceSendPanelBody(kAppName)}',
                          children: [
                            if (_invite case final invite?)
                              _InviteView(invite: invite, onHide: _hideCode)
                            else ...[
                              if (_canShare)
                                ShareSourcesSwitch(
                                  value: _share,
                                  onChanged: _busy
                                      ? null
                                      : (v) => setState(() => _share = v),
                                ),
                              Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  KButton(
                                    label: l.devicesShowCode,
                                    icon: Icons.qr_code_2,
                                    primary: others.isEmpty,
                                    onPressed: _busy ? null : _showCode,
                                  ),
                                  KButton(
                                    key: const ValueKey('devices-setup-new'),
                                    label: l.newDeviceSendAction,
                                    icon: Icons.tv,
                                    onPressed: _busy
                                        ? null
                                        : () => openSendSetup(
                                            context,
                                            scanQr: widget.scanQr,
                                          ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                        _Panel(
                          key: _joinPanel,
                          title: l.devicesJoinTitle,
                          help: l.devicesJoinBody,
                          children: [
                            Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                // BUG-157: a node of its own, or VoiceOver reads the
                                // texts of the whole page as the field's name.
                                Semantics(
                                  container: true,
                                  child: SizedBox(
                                    width: 220,
                                    child: TextField(
                                      key: const ValueKey('devices-code'),
                                      controller: _code,
                                      focusNode: _codeFocus,
                                      keyboardType: TextInputType.number,
                                      maxLength: 7,
                                      decoration: InputDecoration(
                                        labelText: l.devicesCodeField,
                                        counterText: '',
                                      ),
                                      onSubmitted: (v) => _join(v),
                                    ),
                                  ),
                                ),
                                KButton(
                                  label: l.devicesConnect,
                                  icon: Icons.link,
                                  onPressed: _busy
                                      ? null
                                      : () => _join(_code.text),
                                ),
                                if (canScanQr(formFactor) ||
                                    widget.scanQr != null)
                                  KButton(
                                    label: l.devicesScanQr,
                                    icon: Icons.qr_code_scanner,
                                    onPressed: _busy ? null : _scan,
                                  ),
                              ],
                            ),
                          ],
                        ),
                        _FolderSyncPanel(onPair: _showJoin, family: _family),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sync through a shared folder (SYNC-007, SYNC-015). The folder picks
/// itself: the tile only says which one and how it went. «Изменить»
/// (advanced) picks another folder or turns it off; «Автоматически» gives
/// the choice back to the app.
class _FolderSyncPanel extends StatefulWidget {
  const _FolderSyncPanel({required this.onPair, this.family = 0});

  /// «Подключить к семье» when the folder waits for a family (UI-064).
  final VoidCallback onPair;

  /// Changes when this device may have joined a family.
  final int family;

  @override
  State<_FolderSyncPanel> createState() => _FolderSyncPanelState();
}

class _FolderSyncPanelState extends State<_FolderSyncPanel> {
  FolderSyncState _state = FolderSyncState.none;
  List<ManagedSource> _sources = const [];
  bool _loaded = false;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      unawaited(_load());
    }
  }

  @override
  void didUpdateWidget(_FolderSyncPanel old) {
    super.didUpdateWidget(old);
    // UI-064: once this device is in a family the folder works: a round
    // right away instead of «not in the family» for half a minute.
    final sync = Services.read(context).sync;
    if (old.family != widget.family &&
        _state.error == FolderSyncError.unpaired &&
        sync.paired) {
      unawaited(_run(sync.folderSyncNow));
    }
  }

  Future<void> _load() async {
    final services = Services.read(context);
    var sources = const <ManagedSource>[];
    try {
      sources = (await services.sourceManager.list())
          .where((s) => s.type.folderSyncable)
          .toList();
    } catch (_) {}
    var state = FolderSyncState.none;
    try {
      state = await services.sync.folderSync();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _sources = sources;
        _state = state;
      });
    }
  }

  Future<void> _run(Future<FolderSyncState> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final state = await action();
      if (mounted) setState(() => _state = state);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..removeCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(context.l10n.devicesFolderErrorOther)),
          );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _error(FolderSyncError? e) {
    final l = context.l10n;
    return switch (e) {
      null => null,
      FolderSyncError.unavailable => l.devicesFolderErrorUnavailable,
      FolderSyncError.denied => l.devicesFolderErrorDenied,
      FolderSyncError.full => l.devicesFolderErrorFull,
      FolderSyncError.unpaired => null,
      FolderSyncError.other => l.devicesFolderErrorOther,
    };
  }

  /// "just now", "5 min ago", "at 21:40" or "not synced yet".
  String _when(DateTime? lastSync, DateTime now) {
    final l = context.l10n;
    if (lastSync == null) return l.devicesFolderNotYet;
    final minutes = now.difference(lastSync).inMinutes;
    if (minutes < 1) return l.devicesFolderJustNow;
    if (minutes < 60) return l.devicesFolderMinutesAgo(minutes);
    return l.devicesFolderAt(
      MaterialLocalizations.of(context)
          .formatTimeOfDay(TimeOfDay.fromDateTime(lastSync)),
    );
  }

  String _status(FolderSyncState state, DateTime now) {
    final l = context.l10n;
    if (state.mode == FolderSyncMode.off) return l.devicesFolderOffStatus;
    final id = state.sourceId;
    if (id == null) return l.devicesFolderSearching;
    final name = _sources.where((s) => s.id == id).firstOrNull?.name;
    return l.devicesFolderVia(
      name ?? l.devicesFolderUnnamed,
      state.devices == 0
          ? l.devicesFolderOnlyThisDevice
          : l.devicesFolderDeviceCount(state.devices + 1),
      _when(state.lastSync, now),
    );
  }

  /// Advanced: automatic (recommended), one of the folders, or off.
  Future<void> _change() async {
    final l = context.l10n;
    final sync = Services.read(context).sync;
    final state = _state;
    final current = switch (state.mode) {
      FolderSyncMode.auto => 'auto',
      FolderSyncMode.off => 'off',
      FolderSyncMode.manual => 'source:${state.sourceId}',
    };
    final options = <(String, String, String?)>[
      ('auto', l.devicesFolderAuto, l.devicesFolderAutoHint),
      for (final s in _sources) ('source:${s.id}', s.name, null),
      ('off', l.devicesFolderOff, null),
    ];
    final picked = await showKDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(
          l.devicesFolderChangeTitle,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        children: [
          for (final (value, label, hint) in options)
            SimpleDialogOption(
              key: ValueKey('devices-folder-option-$value'),
              onPressed: () => Navigator.of(context).pop(value),
              child: Semantics(
                selected: value == current,
                inMutuallyExclusiveGroup: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      value == current
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label),
                          if (hint != null)
                            Text(
                              hint,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (picked == null || picked == current) return;
    await _run(switch (picked) {
      'auto' => sync.setFolderSyncAuto,
      'off' => () => sync.setFolderSync(null),
      _ => () => sync.setFolderSync(picked.substring('source:'.length)),
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final services = Services.of(context);
    final sync = services.sync;
    final state = _state;
    final error = state.enabled ? _error(state.error) : null;
    final unpaired = state.enabled && state.error == FolderSyncError.unpaired;
    return _Panel(
      title: l.devicesFolderTitle,
      help: l.devicesFolderBody,
      children: [
        Row(
          children: [
            // UI-053: the folder's source as the monitor sees it.
            if (state.sourceId case final id?) ...[
              SourceAvailabilityDot(sourceId: id),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                _status(state, services.clock()),
                key: const ValueKey('devices-folder-status'),
                style: theme.textTheme.bodyLarge,
              ),
            ),
          ],
        ),
        if (state.enabled)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              state.mode == FolderSyncMode.manual
                  ? l.devicesFolderPickedByYou
                  : l.devicesFolderPickedAuto,
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: CalmErrorText(
              error,
              textKey: const ValueKey('devices-folder-error'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
        // UI-064: the folder moves only the family's changes (BUG-040).
        if (unpaired) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.group_off_outlined, color: KColors.accentSoft),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.ui064FolderUnpaired,
                      key: const ValueKey('devices-folder-unpaired'),
                      style: theme.textTheme.bodyLarge,
                    ),
                    Text(
                      l.ui064FolderUnpairedHint,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
        if (state.enabled && state.readOnly)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              l.devicesFolderReadOnly,
              style: theme.textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            if (unpaired)
              KButton(
                key: const ValueKey('devices-folder-pair'),
                primary: true,
                label: l.ui064FolderPair,
                icon: Icons.group_add_outlined,
                onPressed: widget.onPair,
              ),
            KButton(
              key: const ValueKey('devices-folder-change'),
              label: l.devicesFolderChange,
              icon: Icons.tune,
              onPressed: _busy || !sync.available ? null : _change,
            ),
            if (state.mode != FolderSyncMode.off)
              KButton(
                key: const ValueKey('devices-folder-now'),
                label: l.devicesFolderSyncNow,
                icon: Icons.sync,
                onPressed: _busy || !sync.available
                    ? null
                    : () => _run(sync.folderSyncNow),
              ),
          ],
        ),
      ],
    );
  }
}

class _Panel extends StatefulWidget {
  const _Panel({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.help,
  });

  final String title;
  final String? subtitle;

  /// How it works, behind the «i» of the title: the panel itself is for
  /// doing, not for reading.
  final String? help;
  final List<Widget> children;

  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> {
  bool _help = false;

  @override
  Widget build(BuildContext context) {
    final _Panel(:title, :subtitle, :help, :children) = widget;
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 18 : 24),
      child: FocusTraversalGroup(
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: KColors.bgElevated,
            borderRadius: BorderRadius.circular(d.panelRadius * .75),
            border: Border.all(color: KColors.stroke),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleLarge),
                  ),
                  if (help != null)
                    IconButton(
                      key: const ValueKey('devices-help'),
                      tooltip: context.l10n.frameSearchNoticeMore,
                      isSelected: _help,
                      color: KColors.textSecondary,
                      onPressed: () => setState(() => _help = !_help),
                      icon: const Icon(Icons.info_outline, size: 20),
                    ),
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle, style: theme.textTheme.bodySmall),
              ],
              if (_help && help != null) ...[
                const SizedBox(height: 4),
                Text(
                  help,
                  key: const ValueKey('devices-help-text'),
                  style: theme.textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 12),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

/// Twitch on the family's devices (TWI-045): who is signed in, "sign out"
/// on a chosen device and on all of them.
class _TwitchSignInPanel extends StatelessWidget {
  const _TwitchSignInPanel({required this.auth, required this.devices});

  final TwitchAuthSync? auth;
  final List<SyncDevice> devices;

  Future<void> _signOutEverywhere(BuildContext context) async {
    final l = context.l10n;
    // TWI-053: signing out everywhere takes the account's conversations
    // with it; a sign-in that ran out deletes nothing.
    final services = Services.read(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final account = services.twitch.account?.userId;
    final history = account == null ? null : services.visibleHistory;
    var kept = false;
    var synced = false;
    try {
      if (history != null) {
        kept = (await history.people('', limit: 1)).isNotEmpty;
        synced = kept && (await history.status()).sync_ == true;
      }
    } catch (e) {
      debugPrint('Chat history: $e');
    }
    if (!context.mounted) return;
    final ok = await showKDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l.devicesTwitchSignOutAllTitle),
        content: SingleChildScrollView(
          child: Text(
            [
              l.devicesTwitchSignOutAllBody,
              if (kept) ...[
                l.twitchHistorySignOutWarning,
                // Without the sync the other devices keep theirs.
                synced
                    ? l.twitchHistoryDeleteWhereSynced
                    : l.twitchHistoryDeleteWhereHere,
              ],
            ].join('\n\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(l.commonCancel),
          ),
          TextButton(
            key: const ValueKey('devices-twitch-signout-all-confirm'),
            onPressed: () => Navigator.pop(c, true),
            child: Text(l.devicesTwitchSignOutAll),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await auth?.signOutEverywhere();
    if (!kept) return;
    final undone = await showUndoSnack(
      messenger,
      message: l.twitchHistorySignOutDeleted,
      undoLabel: l.commonUndo,
    );
    if (undone) return;
    try {
      await history!.forget(CoreForgetScope.account, id: account!);
    } catch (e) {
      debugPrint('Chat history not deleted: $e');
      messenger?.showSnackBar(
        SnackBar(content: Text(l.twitchHistoryDeleteFailed)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = this.auth;
    if (auth == null) return const SizedBox.shrink();
    final l = context.l10n;
    final theme = Theme.of(context);
    return ValueListenableBuilder<TwitchSharedState>(
      valueListenable: auth.state,
      builder: (context, state, _) {
        if (!state.visible && !state.offHere) return const SizedBox.shrink();
        final login = state.login;
        return _Panel(
          title: l.devicesTwitchTitle,
          subtitle: login == null ? null : l.devicesTwitchAccount(login),
          children: [
            if (state.offHere)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  l.devicesTwitchOffHere,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (state.removedDeviceMaySignIn && login != null)
              Padding(
                key: const ValueKey('devices-twitch-removed-device-warning'),
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: KColors.statusWarning,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l.twitchRevokeRotationWarning,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            for (final d in devices)
              _TwitchDeviceRow(
                device: d,
                active: state.activeOn(d.id),
                onSignOut: () => auth.signOutDevice(d.id),
              ),
            if (login != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: KButton(
                  key: const ValueKey('devices-twitch-signout-all'),
                  label: l.devicesTwitchSignOutAll,
                  icon: Icons.logout,
                  onPressed: () => _signOutEverywhere(context),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _TwitchDeviceRow extends StatelessWidget {
  const _TwitchDeviceRow({
    required this.device,
    required this.active,
    required this.onSignOut,
  });

  final SyncDevice device;
  final bool active;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final name = device.thisDevice
        ? '${device.name} · ${l.devicesThisDeviceTag}'
        : device.name;
    return Padding(
      key: ValueKey('devices-twitch-${device.id}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            active ? Icons.live_tv_outlined : Icons.tv_off_outlined,
            color: active ? KColors.accent : KColors.textTertiary,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  active ? l.devicesTwitchActive : l.devicesTwitchInactive,
                  style: theme.textTheme.labelSmall,
                ),
              ],
            ),
          ),
          if (active)
            KButton(
              key: ValueKey('devices-twitch-signout-${device.id}'),
              label: device.thisDevice
                  ? l.devicesTwitchSignOutHere
                  : l.devicesTwitchSignOutThere,
              onPressed: onSignOut,
            ),
        ],
      ),
    );
  }
}

class _InviteView extends StatelessWidget {
  const _InviteView({required this.invite, required this.onHide});

  final SyncInvite invite;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final until = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(invite.expiresAt));
    final code = '${invite.code.substring(0, 3)} ${invite.code.substring(3)}';
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          code,
          key: const ValueKey('devices-invite-code'),
          style: theme.textTheme.displaySmall?.copyWith(
            letterSpacing: 4,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 6),
        Text(l.devicesCodeHint(until), style: theme.textTheme.bodySmall),
        const SizedBox(height: 14),
        KButton(label: l.devicesHideCode, icon: Icons.close, onPressed: onHide),
      ],
    );
    return LayoutBuilder(
      builder: (context, c) {
        final qr = QrCodeView(
          data: invite.qr,
          size: c.maxWidth < 420 ? 180 : 220,
        );
        if (c.maxWidth < 420) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [qr, const SizedBox(height: 16), details],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            qr,
            const SizedBox(width: 24),
            Expanded(child: details),
          ],
        );
      },
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.device, this.onUnpair});

  final SyncDevice device;
  final VoidCallback? onUnpair;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final icon = switch (device.kind) {
      SyncDeviceKind.phone => Icons.smartphone,
      SyncDeviceKind.tablet => Icons.tablet_mac,
      SyncDeviceKind.tv => Icons.tv,
      SyncDeviceKind.desktop => Icons.computer,
      SyncDeviceKind.server => Icons.dns,
    };
    final base = device.thisDevice
        ? l.devicesThisDeviceTag
        : (device.online ? l.devicesOnline : l.devicesOffline);
    // SYNC-018: a clock far off the family's time.
    final status = device.clockDiverged
        ? '$base · ${l.devicesClockDiverged}'
        : base;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, color: KColors.textSecondary),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.name,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: device.clockDiverged
                            ? KColors.statusWarning
                            : device.online || device.thisDevice
                            ? KColors.statusOk
                            : KColors.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        status,
                        style: theme.textTheme.labelSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          KButton(
            label: device.thisDevice ? l.devicesLeave : l.devicesUnpair,
            onPressed: onUnpair,
          ),
        ],
      ),
    );
  }
}
