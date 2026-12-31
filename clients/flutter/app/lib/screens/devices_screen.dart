// SPDX-License-Identifier: MPL-2.0
//
// Settings → Devices (UI-019): pair this device with the user's other
// devices by QR code or 6-digit code, see which are online, unpair. Paired
// devices sync progress, "Continue watching" and watched marks over the LAN.
// TWI-045: where Twitch is signed in, sign out on a chosen device or on all.
// DSN-054: the devices stand as things, the ones on line are lit; one button
// adds another, its window asks for one thing at a time.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../account/account_controller.dart';
import '../account/account_entry.dart' show accountOffered;
import '../branding.dart';
import '../features/twitch/history/history_forget.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import '../sources/source_manager.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/device_sync.dart';
import '../sync/family_join.dart';
import '../sync/find_devices.dart';
import '../sync/new_device_setup.dart';
import '../theme/kinolune_theme.dart';
import '../twitch/removed_device_warning.dart';
import '../twitch/twitch_auth_sync.dart';
import '../widgets/availability_status.dart';
import '../widgets/calm_error.dart';
import '../widgets/device_art.dart';
import '../widgets/device_tile.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/k_overlays.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/qr_code.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart';
import 'new_device_screen.dart';
import 'qr_scan_screen.dart';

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

/// The words for a failed pairing.
String devicesErrorText(AppLocalizations l, Object e) =>
    switch (e is SyncException ? e.code : SyncErrorCode.other) {
      SyncErrorCode.invalidCode => l.devicesErrorInvalidCode,
      SyncErrorCode.wrongCode => l.devicesErrorWrongCode,
      SyncErrorCode.expired => l.devicesErrorExpired,
      SyncErrorCode.notFound => l.devicesErrorNotFound,
      SyncErrorCode.alreadyPaired => l.devicesErrorAlreadyPaired,
      SyncErrorCode.refused => l.devicesErrorRefused,
      SyncErrorCode.serverInUse => l.serverSyncErrorInUse,
      SyncErrorCode.insecure => l.serverSyncErrorInsecure,
      SyncErrorCode.noAccount => l.accountErrorUnauthorized,
      SyncErrorCode.unavailable => l.devicesUnavailable,
      SyncErrorCode.other => l.devicesErrorOther,
    };

class _DevicesScreenState extends State<DevicesScreen> {
  /// Bumped when this device may have joined a family: the folder tries
  /// again at once (UI-064).
  int _family = 0;
  final _folder = GlobalKey();
  bool _busy = false;

  /// The window «Add a device» says itself what happened.
  bool _adding = false;
  DeviceSync? _sync;
  StreamSubscription<SyncEvent>? _sub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync ??= Services.read(context).sync;
    if (_sub != null) return;
    _sub = _sync!.events.listen(_onEvent);
    unawaited(_readRefused());
  }

  List<RefusedFamilyDevice> _refused = const [];

  Future<void> _readRefused() async {
    if (!_sync!.available) return;
    try {
      final list = await _sync!.refusedDevices();
      if (mounted) setState(() => _refused = list);
    } catch (_) {
      // Read again with the next change of the family.
    }
  }

  Future<void> _forgive(RefusedFamilyDevice d) async {
    try {
      await _sync!.forgiveDevice(d.key);
    } catch (e) {
      if (mounted) _snack(devicesErrorText(context.l10n, e));
    }
    await _readRefused();
  }

  /// The account of this build, if there are accounts.
  AccountController? get _account => accountOffered
      ? sharedAccountController(Services.read(context).secureStore)
      : null;

  Future<void> _findOwn(AccountController account) async {
    await openFindDevices(
      context,
      account: account,
      cloudSync: sharedCloudSyncController(_sync!, account),
    );
    if (mounted) setState(() => _family++);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _onEvent(SyncEvent e) {
    if (!mounted) return;
    switch (e.kind) {
      case SyncEventKind.paired:
        if (!_adding) _snack(context.l10n.devicesPaired(e.name ?? ''));
        setState(() => _family++);
      case SyncEventKind.devicesChanged:
        setState(() => _family++);
        unawaited(_readRefused());
      case SyncEventKind.joinRequests:
        unawaited(_readRefused());
      default:
        break;
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  /// Opens «Add a device»; [join]: straight at the code of the other one
  /// (UI-064).
  Future<void> _add({bool join = false}) async {
    _adding = true;
    final request = await showKForm<String>(
      context: context,
      maxWidth: 520,
      builder: (_) => AddDeviceWindow(
        scanQr: widget.scanQr,
        join: join,
        // UI-064: the folder does not wait for «Done».
        onLinked: () {
          if (mounted) setState(() => _family++);
        },
      ),
    );
    _adding = false;
    if (!mounted) return;
    setState(() => _family++);
    if (request == null) return;
    // UI-046: a new device asks to be set up.
    await openSendSetup(
      context,
      request: request.isEmpty ? null : request,
      scanQr: widget.scanQr,
    );
  }

  Future<void> _unpair(SyncDevice d) async {
    if (_busy) return;
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: d.thisDevice ? l.devicesLeaveTitle : l.devicesUnpairTitle(d.name),
      message: d.thisDevice ? l.devicesLeaveBody : l.devicesUnpairBody(d.name),
      confirmLabel: d.thisDevice ? l.devicesLeave : l.devicesUnpair,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await Services.read(context).sync.unpair(d.id);
    } catch (e) {
      if (mounted) _snack(devicesErrorText(context.l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// What can be done with a device.
  Future<void> _menu(SyncDevice d, BuildContext at) async {
    final l = context.l10n;
    final unpair = await showLongPressMenu<bool>(
      context,
      label: d.name,
      anchor: globalBoxOf(at),
      sectionTitles: [d.name],
      sections: [
        [
          LongPressMenuAction(
            value: true,
            key: ValueKey('devices-unpair-${d.id}'),
            icon: d.thisDevice ? Icons.logout_rounded : Icons.link_off_rounded,
            label: d.thisDevice ? l.devicesLeave : l.devicesUnpair,
            destructive: true,
          ),
        ],
      ],
    );
    if (unpair == true && mounted) await _unpair(d);
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final sync = services.sync;
    final d = KDensity.of(context);
    final l = context.l10n;
    final devices = sync.devices();
    final others = devices.where((x) => !x.thisDevice).toList();
    final me = devices.where((x) => x.thisDevice).firstOrNull;
    Widget row(Widget child) => SliverToBoxAdapter(child: child);
    Widget inset(Widget child) => row(
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: child,
      ),
    );
    return WorkPage(
      title: l.devicesTitle,
      measure: 860,
      slivers: [
        // UI-053: «Синхронизация через NAS на паузе…».
        inset(const SyncPausedPlate()),
        if (!sync.available)
          row(
            WorkFailed(
              icon: Icons.devices_other_rounded,
              text: l.devicesUnavailable,
              action: workWayOut(context),
            ),
          )
        else ...[
          // SYNC-015: join the user's devices in the LAN.
          if (!sync.paired)
            inset(
              FamilyJoinOffer(
                gapAfter: 20,
                onJoined: () {
                  if (mounted) setState(() => _family++);
                },
              ),
            ),
          // SUB-043: the devices of the same account, wherever they are.
          if (_account case final account?
              when canFindDevices(services, account))
            inset(
              Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: SettingsTile(
                  key: const ValueKey('devices-find-own'),
                  icon: Icons.travel_explore_rounded,
                  title: l.findDevicesAction,
                  subtitle: l.findDevicesActionHint,
                  subtitleLines: 2,
                  onTap: () => unawaited(_findOwn(account)),
                ),
              ),
            ),
          row(
            _Stage(
              me: me,
              others: others,
              onDevice: _busy ? null : _menu,
              onAdd: () => unawaited(_add()),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: d.isTv ? 16 : 28)),
          row(
            _FolderSyncPanel(
              // Once linked the offer above it goes: it stays the same one.
              key: _folder,
              onPair: () => unawaited(_add(join: true)),
              family: _family,
            ),
          ),
          // SUB-043: who got «Нет, не я».
          if (_refused.isNotEmpty)
            inset(
              Column(
                key: const ValueKey('devices-refused'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 20),
                  RowsHeading(l.familyRefusedTitle),
                  for (final r in _refused)
                    SettingsTile(
                      key: ValueKey('devices-refused-${r.key}'),
                      icon: Icons.block_rounded,
                      title: r.name,
                      subtitle: l.familyRefusedForgive,
                      onTap: () => unawaited(_forgive(r)),
                    ),
                ],
              ),
            ),
          // TWI-045: the Twitch sign-in of the family.
          if (services.twitchVisible)
            row(
              // It may come after the screen (UI-076).
              ValueListenableBuilder(
                valueListenable: twitchAuthSync,
                builder: (_, shared, _) => _TwitchSignInPanel(
                  auth: widget.twitchAuth ?? shared,
                  devices: devices,
                ),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: d.isTv ? 12 : 20)),
          inset(
            FormMore(
              rowKey: const ValueKey('devices-help'),
              title: l.frameSearchNoticeMore,
              children: [
                KeyedSubtree(
                  key: const ValueKey('devices-help-text'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FormNote(l.devicesSyncNote),
                      FormNote(l.devicesFolderBody),
                      FormNote(l.newDeviceSendPanelBody(kAppName)),
                      if (sync.fingerprint.isNotEmpty)
                        FormNote(l.devicesFingerprint(sync.fingerprint)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// The devices of the user side by side on one floor, as the things they
/// are: the ones on line are lit. Alone, this one stands beside the empty
/// place of the next.
class _Stage extends StatelessWidget {
  const _Stage({
    required this.me,
    required this.others,
    required this.onDevice,
    required this.onAdd,
  });

  final SyncDevice? me;
  final List<SyncDevice> others;
  final void Function(SyncDevice device, BuildContext at)? onDevice;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final add = KButton(
      key: const ValueKey('devices-add'),
      lens: true,
      autofocus: d.isTv,
      icon: Icons.add_rounded,
      label: l.devicesAddTitle,
      onPressed: onAdd,
    );
    if (others.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 12,
          vertical: d.isTv ? 6 : 24,
        ),
        child: Column(
          children: [
            DevicePath(
              maxWidth: 340,
              from: DeviceArt(
                kind: me?.kind ?? SyncDeviceKind.phone,
                height: d.isTv ? 104 : 120,
              ),
              to: DeviceArt(
                kind: me?.kind == SyncDeviceKind.tv
                    ? SyncDeviceKind.phone
                    : SyncDeviceKind.tv,
                height: d.isTv ? 104 : 120,
                lit: false,
              ),
              state: PathState.idle,
            ),
            const SizedBox(height: 24),
            Text(
              l.devicesNone,
              textAlign: TextAlign.center,
              style: theme.titleLarge,
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                l.devicesNoneHint,
                textAlign: TextAlign.center,
                style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
              ),
            ),
            const SizedBox(height: 22),
            add,
          ],
        ),
      );
    }
    final all = [?me, ...others];
    return Column(
      children: [
        FocusTraversalGroup(
          child: LayoutBuilder(
            builder: (context, box) {
              final large = MediaQuery.textScalerOf(context).scale(10) / 10;
              // The largest letters: one under another, words beside.
              final wide = d.isCompact(context) && large >= 1.6;
              final wish = (d.isCompact(context) ? 148.0 : 172.0) * large;
              // Never one lonely thing in a second row: three stand in one.
              final row = all.length == 3 && large < 1.2
                  ? box.maxWidth / 3
                  : box.maxWidth / 2;
              final width = wide
                  ? box.maxWidth
                  : wish > row
                  ? row
                  : wish;
              return Wrap(
                alignment: WrapAlignment.center,
                runSpacing: 14,
                children: [
                  for (final x in all)
                    SizedBox(
                      width: width,
                      // Twice the size is as much as whole words have
                      // room for beside the picture.
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: wide ? 2 : double.infinity,
                        child: _DeviceTile(
                          device: x,
                          onOpen: onDevice,
                          wide: wide,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        SizedBox(height: d.isTv ? 18 : 28),
        add,
      ],
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.device,
    required this.onOpen,
    this.wide = false,
  });

  final bool wide;

  final SyncDevice device;
  final void Function(SyncDevice device, BuildContext at)? onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final base = device.thisDevice
        ? l.devicesThisDeviceTag
        : device.online
        ? l.devicesOnline
        // SUB-039: the remote reaches it all the same.
        : (device.away ? l.devicesAway : l.devicesOffline);
    // SYNC-018: a clock far off the family's time.
    final status = device.clockDiverged
        ? '$base · ${l.devicesClockDiverged}'
        : base;
    final open = onOpen;
    return DeviceTile(
      key: ValueKey('devices-device-${device.id}'),
      name: device.name,
      status: status,
      statusColor: device.clockDiverged ? KColors.statusWarning : null,
      menu: true,
      wide: wide,
      onPress: open == null ? null : (at) => open(device, at),
      art: (context, focus) => DeviceArt(
        kind: device.kind,
        height: d.isTv ? 84 : (d.isCompact(context) ? 76 : 100),
        lit: device.reachable || device.thisDevice,
        focus: focus,
      ),
    );
  }
}

enum _AddStep { ways, show, enter, linked }

/// «Add a device»: the ways there are, then one of them. It pops with the
/// code of a new device to be set up (empty: not scanned yet), otherwise
/// with nothing.
class AddDeviceWindow extends StatefulWidget {
  const AddDeviceWindow({
    super.key,
    this.scanQr,
    this.join = false,
    this.onLinked,
  });

  /// Called at once, while the window still says so.
  final VoidCallback? onLinked;

  final Future<String?> Function(BuildContext context)? scanQr;

  /// Starts at the code of the other device.
  final bool join;

  @override
  State<AddDeviceWindow> createState() => _AddDeviceWindowState();
}

class _AddDeviceWindowState extends State<AddDeviceWindow> {
  final _code = TextEditingController();
  late var _step = widget.join ? _AddStep.enter : _AddStep.ways;
  SyncInvite? _invite;
  String? _error;
  String? _linked;
  SyncDeviceKind? _linkedKind;
  bool _busy = false;

  /// «Передать источники и пароли» with the code; shown when there are any.
  bool _share = true;
  bool _canShare = false;
  DeviceSync? _sync;
  StreamSubscription<SyncEvent>? _sub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sync != null) return;
    final services = Services.read(context);
    _sync = services.sync;
    unawaited(
      hasShareableSources(services.sourceManager).then((can) {
        if (mounted && can) setState(() => _canShare = true);
      }),
    );
    _sub = _sync!.events.listen(_onEvent);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    // Leaving the window closes an open invitation.
    if (_invite != null) unawaited(_sync?.cancelInvite());
    _code.dispose();
    _finish.dispose();
    super.dispose();
  }

  void _onEvent(SyncEvent e) {
    if (!mounted) return;
    switch (e.kind) {
      case SyncEventKind.paired:
        _done(e.name ?? '');
      case SyncEventKind.inviteClosed:
        if (_step == _AddStep.show) setState(() => _invite = null);
      case SyncEventKind.pairingFailed:
        setState(() => _error = context.l10n.devicesPairingFailed);
      default:
        break;
    }
  }

  final _finish = FocusNode(debugLabel: 'devices-linked-done');

  void _done(String name) {
    _linkedTo(name);
    widget.onLinked?.call();
    // The field the remote was in is gone with its question.
    if (!KDensity.of(context).isTv) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _finish.context != null) _finish.requestFocus();
      }),
    );
    WidgetsBinding.instance.scheduleFrame();
  }

  void _linkedTo(String name) => setState(() {
    _linked = name;
    _linkedKind = _sync
        ?.devices()
        .where((d) => !d.thisDevice && d.name == name)
        .firstOrNull
        ?.kind;
    _invite = null;
    _error = null;
    _step = _AddStep.linked;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = devicesErrorText(context.l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showCode() => _run(() async {
    final sync = _sync!;
    if (_canShare && _share) await sync.shareSources();
    final invite = await sync.invite();
    if (!mounted) return unawaited(sync.cancelInvite());
    setState(() => _invite = invite);
  });

  Future<void> _hideCode() async {
    setState(() => _invite = null);
    await _sync!.cancelInvite();
  }

  Future<void> _join(String input) => _run(() async {
    final host = await _sync!.join(input);
    _code.clear();
    if (mounted) _done(host.name);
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
      Navigator.of(context).pop(text);
      return;
    }
    setState(() => _step = _AddStep.enter);
    await _join(text);
  }

  void _back() {
    if (_invite != null) unawaited(_hideCode());
    setState(() {
      _error = null;
      _step = _AddStep.ways;
    });
  }

  @override
  Widget build(BuildContext context) => switch (_step) {
    _AddStep.ways => _ways(context),
    _AddStep.show => _show(context),
    _AddStep.enter => _enter(context),
    _AddStep.linked => _linkedView(context),
  };

  Widget _trouble(BuildContext context) => switch (_error) {
    final error? => FormTrouble(
      child: CalmErrorText(
        error,
        textKey: const ValueKey('devices-add-error'),
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    ),
    null => const SizedBox.shrink(),
  };

  Widget _ways(BuildContext context) {
    final l = context.l10n;
    final camera =
        canScanQr(FormFactorScope.of(context)) || widget.scanQr != null;
    Widget way(
      Key key,
      IconData icon,
      String title,
      String? detail,
      VoidCallback onTap,
    ) => ThingRow(
      key: key,
      picture: ThingPicture(icon: icon),
      title: title,
      detail: detail,
      trailing: const RowChevron(),
      onTap: onTap,
    );
    return FormWindow(
      key: const ValueKey('devices-add-window'),
      place: _step,
      padded: false,
      title: l.devicesAddTitle,
      lead: l.devicesAddLead,
      children: [
        way(
          const ValueKey('devices-show-code'),
          Icons.qr_code_2_rounded,
          l.devicesShowCode,
          l.devicesWayShowHint,
          () {
            setState(() => _step = _AddStep.show);
            // Passwords go along only after they were asked about.
            if (!_canShare) unawaited(_showCode());
          },
        ),
        if (camera)
          way(
            const ValueKey('devices-scan'),
            Icons.qr_code_scanner_rounded,
            l.devicesScanQr,
            null,
            () => unawaited(_scan()),
          ),
        way(
          const ValueKey('devices-enter-code'),
          Icons.dialpad_rounded,
          l.devicesJoinTitle,
          l.devicesWayEnterHint,
          () => setState(() => _step = _AddStep.enter),
        ),
        way(
          const ValueKey('devices-setup-new'),
          Icons.add_to_queue_rounded,
          l.newDeviceSendAction,
          l.devicesWayNewHint,
          () => Navigator.of(context).pop(''),
        ),
      ],
    );
  }

  Widget _show(BuildContext context) {
    final l = context.l10n;
    final invite = _invite;
    return FormWindow(
      place: (_step, invite == null),
      title: l.devicesShowCode,
      onBack: _back,
      main: invite == null
          ? FormAction(
              key: const ValueKey('devices-code-do'),
              icon: Icons.qr_code_2_rounded,
              label: l.devicesShowCode,
              busy: _busy,
              onPressed: () => unawaited(_showCode()),
            )
          : null,
      // One way out: the code is good only while the window is open. The
      // arrow beside the title hides it and goes to the other ways.
      cancelKey: const ValueKey('devices-hide-code'),
      cancelLabel: invite == null ? null : l.commonDismiss,
      children: [
        _trouble(context),
        if (invite != null)
          _InviteView(invite: invite)
        else ...[
          if (_canShare)
            ShareSourcesSwitch(
              value: _share,
              onChanged: _busy ? null : (v) => setState(() => _share = v),
            ),
          FormNote(l.devicesAddBody),
        ],
      ],
    );
  }

  Widget _enter(BuildContext context) {
    final l = context.l10n;
    final camera =
        canScanQr(FormFactorScope.of(context)) || widget.scanQr != null;
    return FormWindow(
      place: _step,
      title: l.devicesJoinTitle,
      lead: l.devicesJoinBody,
      onBack: _back,
      main: FormAction(
        key: const ValueKey('devices-connect'),
        icon: Icons.link_rounded,
        label: l.devicesConnect,
        busy: _busy,
        onPressed: () => unawaited(_join(_code.text)),
      ),
      other: camera
          ? KButton(
              tall: true,
              icon: Icons.qr_code_scanner_rounded,
              label: l.devicesScanQr,
              onPressed: _busy ? null : () => unawaited(_scan()),
            )
          : null,
      children: [
        // BUG-157: a node of its own, or VoiceOver reads the texts of the
        // whole page as the field's name.
        Semantics(
          container: true,
          child: KField(
            fieldKey: const ValueKey('devices-code'),
            label: l.devicesCodeField,
            hint: '000 000',
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            maxLength: 7,
            error: _error,
            // What was wrong with the last code says nothing about this one.
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (v) => unawaited(_join(v)),
          ),
        ),
      ],
    );
  }

  Widget _linkedView(BuildContext context) {
    final l = context.l10n;
    final me = _sync?.devices().where((d) => d.thisDevice).firstOrNull;
    return FormWindow(
      key: const ValueKey('devices-linked'),
      place: _step,
      title: l.devicesLinkedTitle(_linked ?? ''),
      lead: l.devicesLinkedBody,
      // «Done» is the one way out.
      closes: false,
      main: FormAction(
        key: const ValueKey('devices-linked-done'),
        focusNode: _finish,
        autofocus: true,
        icon: Icons.check_rounded,
        label: l.newDeviceSendClose,
        onPressed: () => Navigator.of(context).pop(),
      ),
      children: [
        const SizedBox(height: 6),
        // Both light up together.
        DevicePath(
          maxWidth: 340,
          from: DeviceArt(kind: me?.kind ?? SyncDeviceKind.phone, height: 108),
          to: DeviceArt(kind: _linkedKind ?? SyncDeviceKind.tv, height: 108),
          state: PathState.open,
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

/// Sync through a shared folder (SYNC-007, SYNC-015). The folder picks
/// itself: the tile only says which one and how it went. «Изменить»
/// (advanced) picks another folder or turns it off; «Автоматически» gives
/// the choice back to the app.
class _FolderSyncPanel extends StatefulWidget {
  const _FolderSyncPanel({super.key, required this.onPair, this.family = 0});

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
    final found = _sources.where((s) => s.id == id).firstOrNull?.name;
    final name = found == null ? l.devicesFolderUnnamed : l.placeName(found);
    // Nothing goes through it yet: no devices to count, no last time.
    if (state.error == FolderSyncError.unpaired) return name;
    return l.devicesFolderVia(
      name,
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
    final options = <(String, IconData, String, String?)>[
      (
        'auto',
        Icons.auto_awesome_rounded,
        l.devicesFolderAuto,
        l.devicesFolderAutoHint,
      ),
      for (final s in _sources)
        (
          'source:${s.id}',
          Icons.folder_shared_outlined,
          l.placeName(s.name),
          null,
        ),
      ('off', Icons.block_rounded, l.devicesFolderOff, null),
    ];
    final picked = await showKForm<String>(
      context: context,
      maxWidth: 480,
      builder: (context) => FormWindow(
        title: l.devicesFolderChangeTitle,
        padded: false,
        children: [
          for (final (value, icon, label, hint) in options)
            ThingRow(
              key: ValueKey('devices-folder-option-$value'),
              autofocus: value == current,
              picture: ThingPicture(icon: icon, size: 40),
              title: label,
              detail: hint,
              detailLines: 3,
              selected: value == current,
              trailing: RowTick(on: value == current),
              onTap: () => Navigator.of(context).pop(value),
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
    final theme = Theme.of(context).textTheme;
    final services = Services.of(context);
    final sync = services.sync;
    final state = _state;
    final error = state.enabled ? _error(state.error) : null;
    final unpaired = state.enabled && state.error == FolderSyncError.unpaired;
    final off = state.mode == FolderSyncMode.off;
    final works = !_busy && sync.available;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RowsHeading(l.devicesFolderTitle),
        ThingRow(
          key: const ValueKey('devices-folder-status'),
          picture: ThingPicture(
            icon: off
                ? Icons.folder_off_outlined
                : Icons.folder_shared_outlined,
            busy: _busy,
            tone: error == null ? null : KColors.statusProblem,
          ),
          title: _status(state, services.clock()),
          titleStyle: theme.titleSmall,
          semanticLabel:
              '${_status(state, services.clock())}. '
              '${l.devicesFolderChange}',
          detail: !state.enabled
              ? null
              : state.mode == FolderSyncMode.manual
              ? l.devicesFolderPickedByYou
              : l.devicesFolderPickedAuto,
          detailKey: const ValueKey('devices-folder-picked'),
          below: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    error,
                    key: const ValueKey('devices-folder-error'),
                    style: rowDetailStyle(context)?.copyWith(
                      color: RowInk.of(context) ?? KColors.textPrimary,
                    ),
                  ),
                ),
              if (state.enabled && state.readOnly)
                Text(l.devicesFolderReadOnly, style: rowDetailStyle(context)),
            ],
          ),
          // UI-053: the folder's source as the monitor sees it.
          trailing: switch (state.sourceId) {
            final id? when !unpaired => SourceAvailabilityDot(sourceId: id),
            _ => null,
          },
          actions: [
            // Without a network source there is nothing to look in.
            if (!off &&
                !unpaired &&
                (state.sourceId != null ||
                    _sources.any((s) => s.type != SourceType.local)))
              RowButton(
                key: const ValueKey('devices-folder-now'),
                icon: Icons.sync_rounded,
                label: l.devicesFolderSyncNow,
                onPressed: works ? () => _run(sync.folderSyncNow) : null,
              ),
            RowButton(
              key: const ValueKey('devices-folder-change'),
              icon: Icons.tune_rounded,
              label: l.devicesFolderChange,
              onPressed: works ? _change : null,
            ),
          ],
        ),
        // UI-064: the folder moves only the family's changes (BUG-040).
        if (unpaired)
          WorkNotice(
            icon: Icons.group_off_outlined,
            text: l.ui064FolderUnpaired,
            textKey: const ValueKey('devices-folder-unpaired'),
            margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: KButton(
                  key: const ValueKey('devices-folder-pair'),
                  label: l.ui064FolderPair,
                  icon: Icons.group_add_outlined,
                  onPressed: widget.onPair,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Twitch on the family's devices (TWI-045): who is signed in, "sign out"
/// on a chosen device and on all of them.
class _TwitchSignInPanel extends StatelessWidget {
  const _TwitchSignInPanel({required this.auth, required this.devices});

  final TwitchAuthSync? auth;
  final List<SyncDevice> devices;

  Future<void> _signOutEverywhere(BuildContext context) {
    final l = context.l10n;
    return signOutAndForget(
      context,
      // Signed out here, the family's sign-in is still the one that ends.
      account:
          auth?.state.value.userId ??
          Services.read(context).twitch.account?.userId,
      signOut: () async => auth?.signOutEverywhere(),
      title: l.devicesTwitchSignOutAllTitle,
      body: l.devicesTwitchSignOutAllBody,
      action: l.devicesTwitchSignOutAll,
      confirmKey: const ValueKey('devices-twitch-signout-all-confirm'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = this.auth;
    if (auth == null) return const SizedBox.shrink();
    final l = context.l10n;
    return ValueListenableBuilder<TwitchSharedState>(
      valueListenable: auth.state,
      builder: (context, state, _) {
        if (!state.visible && !state.offHere) return const SizedBox.shrink();
        final login = state.login;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RowsHeading(l.devicesTwitchTitle),
            if (login != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(
                  l.devicesTwitchAccount(login),
                  style: rowDetailStyle(context),
                ),
              ),
            if (state.offHere)
              WorkNotice(
                icon: Icons.logout_rounded,
                text: l.devicesTwitchOffHere,
              ),
            if (state.removedDeviceMaySignIn)
              RemovedDeviceWarning(auth: auth, state: state),
            for (final d in devices)
              _TwitchDeviceRow(
                device: d,
                active: state.activeOn(d.id),
                onSignOut: () => auth.signOutDevice(d.id),
              ),
            if (login != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: KButton(
                    key: const ValueKey('devices-twitch-signout-all'),
                    label: l.devicesTwitchSignOutAll,
                    icon: Icons.logout_rounded,
                    onPressed: () => _signOutEverywhere(context),
                  ),
                ),
              ),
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
    return ThingRow(
      key: ValueKey('devices-twitch-${device.id}'),
      picture: ThingPicture(
        icon: deviceIcon(device.kind),
        tone: active ? null : KColors.textTertiary,
      ),
      title: device.thisDevice
          ? '${device.name} · ${l.devicesThisDeviceTag}'
          : device.name,
      detail: active ? l.devicesTwitchActive : l.devicesTwitchInactive,
      actions: [
        if (active)
          RowButton(
            key: ValueKey('devices-twitch-signout-${device.id}'),
            icon: Icons.logout_rounded,
            label: device.thisDevice
                ? l.devicesTwitchSignOutHere
                : l.devicesTwitchSignOutThere,
            onPressed: onSignOut,
          ),
      ],
    );
  }
}

/// The code of this device on a plate of light, the same code as digits.
class _InviteView extends StatelessWidget {
  const _InviteView({required this.invite});

  final SyncInvite invite;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final until = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(invite.expiresAt));
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            spacedCode(invite.code),
            key: const ValueKey('devices-invite-code'),
            style: theme.displaySmall?.copyWith(
              letterSpacing: 4,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l.devicesCodeHint(until),
          textAlign: TextAlign.center,
          style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
        ),
      ],
    );
    final qr = QrCodeView(data: invite.qr, size: d.isTv ? 210 : 232);
    return LayoutBuilder(
      builder: (context, c) => d.isTv && c.maxWidth > 500
          ? Row(
              children: [
                qr,
                const SizedBox(width: 28),
                Expanded(child: words),
              ],
            )
          : Column(
              children: [
                const SizedBox(height: 4),
                qr,
                const SizedBox(height: 20),
                words,
                const SizedBox(height: 8),
              ],
            ),
    );
  }
}
