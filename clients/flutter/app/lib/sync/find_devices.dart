// SPDX-License-Identifier: MPL-2.0
//
// SUB-043 (ADR-0263): what a device shows right after signing in. It looks
// for the other devices of the same account, asks them to let it in and says
// what is needed of the person now: a tap there, a look at four pictures, or
// to open Kinolune on the other device. At home nothing of this goes through
// our backend; away from home (Kinolune+) the frames go through the account's
// stream, which [CloudSyncController.searching] keeps open.
//
// Once let in, the page fills with what has already come: sync brings the
// sources first, and with the first of them there is something to watch.

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../account/account_controller.dart';
import '../account/account_devices_screen.dart';
import '../integration/player.dart' show ScrollFade;
import '../l10n/l10n.dart';
import '../profiles/profile_picker.dart';
import '../screens/add_source_dialog.dart' show showAddSourceDialog;
import '../screens/server_setup_screen.dart' show FoundKinoluneServers;
import '../services/app_services.dart';
import '../sources/source_manager.dart' show SourceType;
import '../theme/kinolune_theme.dart';
import '../widgets/device_art.dart';
import '../widgets/focusable.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/page_bar.dart';
import 'cloud_sync_controller.dart';
import 'device_sync.dart';
import 'family_join.dart' show FamilyJoinOffer;
import 'join_pictures.dart';

/// Whether there is anything to look for: sync runs here, no other device
/// yet, and the person is signed in.
bool canFindDevices(AppServices services, AccountController account) =>
    services.sync.available &&
    !services.sync.paired &&
    account.phase == AccountPhase.signedIn;

/// Opens the search; [onWatch] runs on «Смотреть» (the first run ends then).
/// [onAlone]: nobody was found or looked for, the first run goes on with its
/// next step instead of showing the page before it again (SUB-051).
Future<void> openFindDevices(
  BuildContext context, {
  required AccountController account,
  CloudSyncController? cloudSync,
  VoidCallback? onWatch,
  VoidCallback? onAlone,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => FindDevicesPage(
      account: account,
      cloudSync: cloudSync,
      onWatch: onWatch,
      onAlone: onAlone,
    ),
  ),
);

/// The same «Готово» for a device let in by a neighbour of its own
/// (BUG-495): nothing is searched.
Future<void> openJoined(
  BuildContext context, {
  required VoidCallback onWatch,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => FindDevicesPage.joined(onWatch: onWatch),
  ),
);

enum _View { search, alone, failed, done }

class FindDevicesPage extends StatefulWidget {
  const FindDevicesPage({
    super.key,
    required AccountController this.account,
    this.cloudSync,
    this.onWatch,
    this.onAlone,
    this.patience = const Duration(seconds: 15),
  });

  /// This device is among the others already.
  const FindDevicesPage.joined({super.key, this.onWatch})
    : onAlone = null,
      account = null,
      cloudSync = null,
      patience = Duration.zero;

  /// Null: there is nothing to search for any more.
  final AccountController? account;
  final CloudSyncController? cloudSync;
  final VoidCallback? onWatch;
  final VoidCallback? onAlone;

  /// How long nobody may answer before the page says what to do.
  final Duration patience;

  @override
  State<FindDevicesPage> createState() => _FindDevicesPageState();
}

class _FindDevicesPageState extends State<FindDevicesPage> {
  late final AppServices _services = Services.read(context);
  DeviceSync get _sync => _services.sync;

  _View _view = _View.search;
  OwnSearch _now = const OwnSearch(OwnSearchState.looking);

  /// Nobody has answered for [FindDevicesPage.patience].
  bool _nobody = false;
  Timer? _patience;

  /// The person answered the pictures here, the other device not yet.
  bool _said = false;

  /// It was let in at home: nobody asked this side whether the others are
  /// the person's, so the page offers the way back.
  bool _home = true;

  /// BUG-488: devices in this network that do not say whose they are: signed
  /// out, or of a version that knows no account yet. They let this one in
  /// after a tap and a look at the code.
  bool _near = false;

  /// The person's own servers when the search began.
  late final Set<String> _servers = _ownServers();

  Set<String> _ownServers() => {
    for (final s in _services.managedSources)
      if (s.type.ownServer) s.id,
  };

  /// Another value: an older loop is over.
  int _turn = 0;

  @override
  void initState() {
    super.initState();
    if (widget.account == null) {
      _view = _View.done;
      return;
    }
    widget.cloudSync?.searching = true;
    widget.cloudSync?.addListener(_stepped);
    widget.account?.addListener(_registered);
    // SUB-051: the account itself may let this device in.
    unawaited(widget.cloudSync?.look());
    _servers;
    _refusedBy = _whyRefused();
    unawaited(_look());
  }

  @override
  void dispose() {
    _turn++;
    _patience?.cancel();
    widget.cloudSync?.removeListener(_stepped);
    widget.account?.removeListener(_registered);
    widget.cloudSync?.searching = false;
    if (_view == _View.search) _quietly(_sync.findOwnStop());
    super.dispose();
  }

  /// BUG-679: why the account takes no more devices, while that is what this
  /// one waits for; without Kinolune+ it looks at home only.
  String? _refusedBy;

  String? _whyRefused() => switch (widget.account) {
    final a? when a.allows('cloud_sync') => a.deviceRefused,
    _ => null,
  };

  void _registered() {
    final why = _whyRefused();
    if (!mounted || why == _refusedBy) return;
    setState(() => _refusedBy = why);
    // There is a place now: the account may let this device in.
    if (why == null && _view == _View.search) {
      unawaited(widget.cloudSync?.look());
      _again();
    }
  }

  Future<void> _devices() async {
    final account = widget.account!;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AccountDevicesScreen(controller: account),
      ),
    );
    if (mounted) await account.refresh();
  }

  /// The others are here, or there are none: nothing is searched any more.
  void _stepped() {
    final step = widget.cloudSync?.step;
    if (!mounted || _view != _View.search) return;
    if (step == AccountStep.joined || _sync.paired) {
      _home = false;
      _quietly(_sync.findOwnStop());
      return _joined();
    }
    if (step == AccountStep.created) return _first();
    // BUG-721: the others are there, and one of them has to be opened.
    setState(() {});
  }

  /// The account has others, which have not handed it their key yet.
  bool get _waits => widget.cloudSync?.step == AccountStep.waiting;

  /// The account has no other devices yet: nothing to wait for here.
  void _first() {
    _turn++;
    // Told again while the page goes away, it would take the next one too.
    widget.cloudSync?.removeListener(_stepped);
    _leave();
  }

  /// Without the others.
  void _leave() {
    final nav = Navigator.of(context);
    final on = widget.onAlone;
    if (on == null) return nav.pop();
    nav.popUntil((r) => r.isFirst);
    on();
  }

  static void _quietly(Future<void> f) =>
      unawaited(f.then((_) {}, onError: (Object _) {}));

  /// «Откройте Kinolune на другом…» comes after a while of silence.
  void _waitForSomebody() {
    _patience ??= Timer(widget.patience, () {
      if (mounted) setState(() => _nobody = true);
    });
  }

  Future<void> _look() async {
    final turn = ++_turn;
    bool over() => !mounted || turn != _turn;
    _waitForSomebody();
    try {
      // The sign-in may be news to the core, too.
      await _sync.setAccount(widget.account?.account?.id);
      await _sync.findOwn();
      while (!over()) {
        final now = await _sync.findOwnStep(const Duration(seconds: 4));
        if (over()) return;
        if (now.state == OwnSearchState.joined) return _joined();
        _show(now);
        if (now.state == OwnSearchState.looking && !_near) {
          final near = await _sync.familiesNearby();
          if (over()) return;
          if (near.isNotEmpty) setState(() => _near = true);
        }
        // Signed in to the server found here, and its form is closed.
        if (!mounted) return;
        if (ModalRoute.of(context)?.isCurrent ?? true) {
          if (_ownServers().difference(_servers).isNotEmpty) return _watch();
        }
      }
    } on SyncException catch (e) {
      if (over()) return;
      // Let in by a code, or it let the other one in itself.
      // SUB-051: or only the account is with it.
      if (e.code == SyncErrorCode.alreadyPaired) {
        return _sync.paired ? _joined() : _first();
      }
      _patience?.cancel();
      setState(() => _view = _View.failed);
    }
  }

  void _show(OwnSearch now) {
    if (now.state == OwnSearchState.looking) {
      _waitForSomebody();
    } else {
      _patience?.cancel();
      _patience = null;
      _nobody = false;
    }
    if (now.state == OwnSearchState.asking) {
      _home = !(now.families.firstOrNull?.away ?? false);
      if (now.confirm) _said = false;
    }
    setState(() => _now = now);
  }

  void _joined() {
    // SUB-051: the account let it in, whoever heard of it first.
    if (widget.cloudSync?.keys ?? false) _home = false;
    _turn++;
    _patience?.cancel();
    widget.cloudSync?.searching = false;
    setState(() => _view = _View.done);
  }

  void _again() {
    _patience?.cancel();
    _patience = null;
    setState(() {
      _nobody = _said = _near = false;
      _now = const OwnSearch(OwnSearchState.looking);
    });
    if (_view != _View.search) {
      setState(() => _view = _View.search);
      unawaited(_look());
      return;
    }
    _waitForSomebody();
    _quietly(_sync.findOwnAgain());
  }

  void _confirm() {
    setState(() => _said = true);
    _quietly(_sync.findOwnConfirm());
  }

  void _alone() {
    _turn++;
    _patience?.cancel();
    _patience = null;
    _quietly(_sync.findOwnStop());
    setState(() => _view = _View.alone);
  }

  /// To the library. With several people the app does not pick one itself.
  void _watch() {
    final nav = Navigator.of(context);
    final several = _services.profileControl.all.length > 1;
    // BUG-795: the others may come after this press.
    if (!several) {
      _services.profileControl.askWhenOthersCome(
        widget.cloudSync ?? cloudSyncOfApp.value,
      );
    }
    nav.popUntil((r) => r.isFirst);
    widget.onWatch?.call();
    if (several) {
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const ProfilePickerScreen(canLeave: false),
          ),
        ),
      );
    }
  }

  Future<void> _notMine() async {
    final l = context.l10n;
    final sure = await confirmDestructive(
      context,
      title: l.devicesLeaveTitle,
      message: l.devicesLeaveBody,
      confirmLabel: l.devicesLeave,
      confirmKey: const ValueKey('find-devices-leave'),
    );
    if (!sure || !mounted) return;
    final me = _sync.deviceId;
    try {
      await _sync.unpair(me);
    } on SyncException {
      // It stays in «Устройства», where the same can be done again.
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _server() async {
    final added = await showAddSourceDialog(context, type: SourceType.kinolune);
    if (added != null && mounted) _watch();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Scaffold(
      key: const ValueKey('find-devices'),
      appBar: kLargeTitleBar(context, '', centerTitle: true),
      body: LayoutBuilder(
        builder: (context, box) => ScrollFade(
          extent: 24,
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: box.maxHeight,
                minWidth: box.maxWidth,
              ),
              child: Center(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    d.pageInsets.left,
                    4,
                    d.pageInsets.right,
                    d.bottomOf(context) + 24,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: d.isTv ? 620 : 480),
                    child: _page(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context) => switch (_view) {
    _View.search => switch (_now.state) {
      OwnSearchState.choose => _choose(context),
      OwnSearchState.asking => _asking(context),
      OwnSearchState.refused => _refused(context),
      _ when _waits => _nobodyThere(context),
      _ when _near => _nearby(context),
      _ when _refusedBy != null => _full(context, _refusedBy!),
      _ => _nobody ? _nobodyThere(context) : _looking(context),
    },
    _View.alone => _aloneHere(context),
    _View.failed => _failed(context),
    _View.done => ListenableBuilder(
      listenable: _services,
      builder: (context, _) => _done(context),
    ),
  };

  // ---------------------------------------------------------------- states

  String get _others => _now.families.firstOrNull?.devices.join(', ') ?? '';

  Widget _skip(AppLocalizations l) => KButton(
    key: const ValueKey('find-devices-skip'),
    label: l.findDevicesSkip,
    autofocus: _tv,
    onPressed: _leave,
  );

  bool get _tv => KDensity.of(context).isTv;

  Widget _looking(BuildContext context) {
    final l = context.l10n;
    return _State(
      name: 'looking',
      path: PathState.busy,
      title: l.findDevicesLooking,
      text: [l.findDevicesLookingHint],
      below: const FoundKinoluneServers(main: true),
      actions: [_skip(l)],
    );
  }

  Widget _nearby(BuildContext context) {
    final l = context.l10n;
    return _State(
      name: 'near',
      path: PathState.busy,
      title: l.findDevicesLooking,
      below: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FamilyJoinOffer(
            main: true,
            art: false,
            gapAfter: 16,
            onOffer: (there) {
              if (!there && mounted) setState(() => _near = false);
            },
          ),
          const FoundKinoluneServers(),
        ],
      ),
      actions: [_skip(l)],
    );
  }

  Widget _full(BuildContext context, String why) {
    final l = context.l10n;
    final often = why == AccountController.deviceRotationLimit;
    return _State(
      name: 'full',
      path: PathState.idle,
      title: often ? l.findDevicesTooOften : l.findDevicesFull,
      text: [often ? l.findDevicesTooOftenHint : l.findDevicesFullHint],
      below: const FoundKinoluneServers(),
      actions: [
        if (!often && (widget.account?.knowsDevices ?? false))
          KButton(
            key: const ValueKey('find-devices-list'),
            lens: true,
            icon: Icons.devices_rounded,
            autofocus: _tv,
            label: l.accountDevicesTitle,
            onPressed: () => unawaited(_devices()),
          ),
        KButton(
          key: const ValueKey('find-devices-skip'),
          label: l.findDevicesSkip,
          autofocus: _tv && often,
          onPressed: _leave,
        ),
      ],
    );
  }

  Widget _nobodyThere(BuildContext context) {
    final l = context.l10n;
    final plus = widget.account?.allows('cloud_sync') ?? false;
    final apple = switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS => true,
      _ => false,
    };
    return _State(
      name: 'nobody',
      path: PathState.busy,
      title: l.findDevicesNobody,
      text: [
        plus ? l.findDevicesNobodyPlus : l.findDevicesNobodyHome,
        if (apple && !plus) l.findDevicesNetworkApple,
      ],
      below: FoundKinoluneServers(main: !_waits),
      actions: [
        _skip(l),
        KButton(
          key: const ValueKey('find-devices-no-others'),
          label: l.findDevicesNoOthers,
          onPressed: _alone,
        ),
      ],
    );
  }

  Widget _choose(BuildContext context) {
    final l = context.l10n;
    return _State(
      name: 'choose',
      path: PathState.idle,
      title: l.findDevicesChoose,
      column: true,
      actions: [
        for (final (n, f) in _now.families.indexed)
          KButton(
            key: ValueKey('find-devices-${f.familyId}'),
            icon: Icons.devices_rounded,
            autofocus: _tv && n == 0,
            expand: true,
            label: f.devices.join(', '),
            onPressed: () => _quietly(_sync.findOwnChoose(f.familyId)),
          ),
      ],
    );
  }

  Widget _asking(BuildContext context) {
    final l = context.l10n;
    // Older builds compare a code.
    final sign = switch ((_now.pictures, _now.shortCode)) {
      (final p?, _) => JoinPictures(p),
      (_, final code?) => CodePlate(code),
      // The other device has not answered yet: a second or so.
      _ => null,
    };
    if (_now.confirm && !_said) {
      return _State(
        name: 'confirm',
        path: PathState.busy,
        title: l.findDevicesIsYours(_others),
        text: [l.findDevicesSameQuestion],
        sign: sign,
        actions: [
          KButton(
            key: const ValueKey('find-devices-yes'),
            lens: true,
            icon: Icons.check_rounded,
            label: l.findDevicesYesSame,
            onPressed: sign == null ? null : _confirm,
          ),
          KButton(
            key: const ValueKey('find-devices-no'),
            tall: true,
            // A stray OK of the remote joins nobody.
            autofocus: _tv,
            label: l.findDevicesNo,
            onPressed: _again,
          ),
        ],
      );
    }
    return _State(
      name: 'asking',
      path: PathState.busy,
      title: l.findDevicesConfirmOn(_others),
      text: [
        if (sign != null)
          _now.pictures == null
              ? l.findDevicesSameCode
              : l.findDevicesSamePictures,
      ],
      sign: sign,
      actions: [
        KButton(
          key: const ValueKey('find-devices-cancel'),
          label: l.commonCancel,
          autofocus: _tv,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _refused(BuildContext context) {
    final l = context.l10n;
    return _State(
      name: 'refused',
      path: PathState.broken,
      title: l.findDevicesRefused,
      text: [l.findDevicesRefusedHint],
      actions: [_ask(l), _skip(l)],
    );
  }

  Widget _failed(BuildContext context) {
    final l = context.l10n;
    return _State(
      name: 'failed',
      path: PathState.broken,
      title: l.familyJoinFailed,
      actions: [_ask(l), _skip(l)],
    );
  }

  Widget _ask(AppLocalizations l) => KButton(
    key: const ValueKey('find-devices-again'),
    label: l.findDevicesAgain,
    icon: Icons.refresh_rounded,
    onPressed: _again,
  );

  Widget _aloneHere(BuildContext context) {
    final l = context.l10n;
    return _State(
      name: 'alone',
      path: PathState.idle,
      to: SyncDeviceKind.server,
      title: l.findDevicesAlone,
      text: [l.findDevicesAloneServer, l.findDevicesAloneNo],
      actions: [
        KButton(
          key: const ValueKey('find-devices-server'),
          lens: true,
          icon: Icons.dns_rounded,
          autofocus: _tv,
          label: l.findDevicesServer,
          onPressed: () => unawaited(_server()),
        ),
        KButton(
          key: const ValueKey('find-devices-fresh'),
          tall: true,
          label: l.findDevicesFresh,
          onPressed: () {
            unawaited(widget.cloudSync?.alone());
            _leave();
          },
        ),
      ],
    );
  }

  Widget _done(BuildContext context) {
    final l = context.l10n;
    final here = _services.managedSources
        .map((s) => l.placeName(s.name))
        .join(', ');
    return _State(
      name: 'done',
      path: PathState.open,
      title: l.findDevicesDone,
      text: [here.isEmpty ? l.findDevicesDoneHint : l.findDevicesArrived(here)],
      actions: [
        KButton(
          key: const ValueKey('find-devices-watch'),
          lens: true,
          icon: Icons.play_arrow_rounded,
          autofocus: _tv,
          label: l.findDevicesWatch,
          onPressed: _watch,
        ),
        if (_home && _sync.paired)
          KButton(
            key: const ValueKey('find-devices-not-mine'),
            tall: true,
            label: l.findDevicesNotMine,
            onPressed: () => unawaited(_notMine()),
          ),
      ],
    );
  }
}

/// One state of the page: this device, the other one and the way between
/// them, one sentence, what to compare, what can be done.
class _State extends StatelessWidget {
  const _State({
    required this.name,
    required this.path,
    required this.title,
    this.text = const [],
    this.sign,
    this.below,
    required this.actions,
    this.to,
    this.column = false,
  });

  final String name;
  final PathState path;
  final String title;
  final List<String> text;
  final Widget? sign;

  /// What was found in this network; takes no room while there is nothing.
  final Widget? below;
  final List<Widget> actions;

  /// The other device, a TV or a phone when it is not known.
  final SyncDeviceKind? to;

  /// The actions stand under each other.
  final bool column;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final here = thisDeviceKind(context);
    final height = d.isTv ? 76.0 : 96.0;
    // Very large text: what is said comes before the picture of it.
    final large = MediaQuery.textScalerOf(context).scale(16) / 16 > 1.35;
    return Column(
      key: ValueKey('find-devices-$name'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!large || d.isTv) ...[
          DevicePath(
            maxWidth: 320,
            from: DeviceArt(kind: here, height: height),
            to: DeviceArt(
              kind:
                  to ??
                  (here == SyncDeviceKind.desktop
                      ? SyncDeviceKind.phone
                      : SyncDeviceKind.desktop),
              height: height,
              lit: path == PathState.open,
            ),
            state: path,
          ),
          SizedBox(height: d.isTv ? 18 : 28),
        ],
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: theme.headlineSmall,
          ),
        ),
        for (final t in text) ...[
          const SizedBox(height: 10),
          Text(
            t,
            textAlign: TextAlign.center,
            style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
          ),
        ],
        if (sign case final s?) ...[SizedBox(height: d.isTv ? 18 : 24), s],
        SizedBox(height: d.isTv ? 22 : 30),
        ?below,
        FocusTraversalGroup(
          child: column
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (n, a) in actions.indexed) ...[
                      if (n > 0) const SizedBox(height: 12),
                      a,
                    ],
                  ],
                )
              : Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: d.isTv ? 20 : 12,
                  runSpacing: 12,
                  children: actions,
                ),
        ),
      ],
    );
  }
}
