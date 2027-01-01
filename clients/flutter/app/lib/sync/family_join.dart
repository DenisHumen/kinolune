// SPDX-License-Identifier: MPL-2.0
//
// Joining the family over the LAN without a code (SYNC-015, ADR-0159).
//
// A new device sees the user's devices on the LAN ([FamilyJoinOffer]:
// «Присоединиться к вашим устройствам?»). One tap asks to join; the new
// device shows a short code. Every trusted device in the LAN shows the
// request ([FamilyJoinHost] → [FamilyJoinDialog]) with the device's name,
// kind and the same code; one «Разрешить» on any of them lets it in, and
// profiles and progress come over sync. Without it nothing is shared.
// «Нет, не я» has the focus on a TV: a stray OK does not let a stranger in.
//
// SUB-043 (ADR-0263): a device that signed in to the same account asks by
// itself (find_devices.dart). Both screens show the same four pictures, an
// older build the short code. A child's profile never answers. After «Нет, не
// я» the host says what it may mean, and each device tells once of another
// one that was let in elsewhere.

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../account/account_controller.dart';
import '../branding.dart';
import '../l10n/l10n.dart';
import '../profiles/profile_controller.dart';
import '../screens/devices_screen.dart' show devicesErrorText;
import '../services/app_services.dart';
import '../services/preferences.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/device_art.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart'
    show kinolunePlusActive, kinolunePlusLaunched;
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/pad_unless_empty.dart';
import '../widgets/shift_guard.dart';
import '../widgets/stable_semantics_slot.dart';
import 'cloud_sync_controller.dart';
import 'device_sync.dart';
import 'family_notice.dart';
import 'find_devices.dart';
import 'join_pictures.dart';

/// The kind of a device in a sentence.
String familyJoinKindName(AppLocalizations l, SyncDeviceKind kind) =>
    switch (kind) {
      SyncDeviceKind.phone => l.familyJoinKindPhone,
      SyncDeviceKind.tablet => l.familyJoinKindTablet,
      SyncDeviceKind.tv => l.familyJoinKindTv,
      SyncDeviceKind.desktop => l.familyJoinKindDesktop,
      SyncDeviceKind.server => l.familyJoinKindServer,
    };

// ------------------------------------------------------- trusted device

/// Shows a [FamilyJoinDialog] on this trusted device for each new device
/// that asks to join, one at a time. Nothing while sync cannot run.
class FamilyJoinHost extends StatefulWidget {
  const FamilyJoinHost({
    super.key,
    required this.sync,
    required this.navigatorKey,
    required this.child,
    this.canShareSources = _none,
    this.profiles,
    this.account,
    this.held,
  });

  final DeviceSync sync;

  /// Who watches here: a restricted profile does not answer.
  final ProfileController? profiles;

  /// The account the devices are signed in to; read when it is needed.
  final AccountController Function()? account;

  /// While true (a film plays) news waits; a question does not.
  final ValueListenable<bool>? held;

  /// Whether this device has network sources to hand over.
  final Future<bool> Function() canShareSources;

  static Future<bool> _none() async => false;

  /// The app's navigator: the dialog opens on it.
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<FamilyJoinHost> createState() => _FamilyJoinHostState();
}

class _FamilyJoinHostState extends State<FamilyJoinHost> {
  StreamSubscription<SyncEvent>? _sub;

  /// Requests shown once (answered or dismissed) are not shown again.
  final Set<String> _seen = {};

  /// Shown in a restricted profile, which cannot answer: shown again once a
  /// grown-up is here.
  final Set<String> _seenByKid = {};

  /// The request (or the device of a piece of news) whose dialog is up, and
  /// the live list it follows.
  String? _shown;
  final _requests = ValueNotifier<List<FamilyJoinRequest>>(const []);

  /// News that came while the app was out of sight waits for it.
  late final AppLifecycleListener _app;

  @override
  void initState() {
    super.initState();
    _app = AppLifecycleListener(onShow: () => unawaited(_refresh()));
    _attach();
    widget.profiles?.addListener(_again);
    widget.held?.addListener(_again);
  }

  @override
  void didUpdateWidget(FamilyJoinHost old) {
    super.didUpdateWidget(old);
    if (old.sync != widget.sync) {
      unawaited(_sub?.cancel());
      _sub = null;
      _attach();
    }
    if (old.profiles != widget.profiles) {
      old.profiles?.removeListener(_again);
      widget.profiles?.addListener(_again);
    }
    if (old.held != widget.held) {
      old.held?.removeListener(_again);
      widget.held?.addListener(_again);
    }
  }

  @override
  void dispose() {
    _app.dispose();
    widget.profiles?.removeListener(_again);
    widget.held?.removeListener(_again);
    unawaited(_sub?.cancel());
    _requests.dispose();
    super.dispose();
  }

  void _attach() {
    if (!widget.sync.available) return;
    _sub = widget.sync.events.listen((e) {
      if (e.kind == SyncEventKind.joinRequests ||
          e.kind == SyncEventKind.newDevices) {
        unawaited(_refresh());
      }
    }, onError: (_) {});
    unawaited(_refresh());
  }

  bool get _restricted => widget.profiles?.restricted ?? false;

  /// Nobody has said yet who watches, or the app waits for its PIN.
  bool get _nobodyHere {
    final p = widget.profiles;
    return p != null && (p.locked || p.pickerPending);
  }

  (bool, bool, bool)? _here;

  /// Who watches changed, or a film ended: what waited for it.
  void _again() {
    final here = (_nobodyHere, _restricted, widget.held?.value ?? false);
    if (here == _here) return;
    _here = here;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    List<FamilyJoinRequest> list;
    try {
      list = await widget.sync.joinRequests();
    } catch (_) {
      list = const [];
    }
    if (!mounted) return;
    _requests.value = list;
    if (_shown != null || _nobodyHere) return;
    final kid = _restricted;
    final next = list
        .where(
          (r) => !_seen.contains(r.ask) && !(kid && _seenByKid.contains(r.ask)),
        )
        .firstOrNull;
    if (next != null) return _show(next);
    if (kid || (widget.held?.value ?? false)) return;
    await _tellNews();
  }

  /// «Phone» теперь среди ваших устройств: once on every device that did not
  /// let it in itself.
  Future<void> _tellNews() async {
    final List<NewFamilyDevice> news;
    try {
      news = await widget.sync.newDevices();
    } catch (_) {
      return;
    }
    final ctx = widget.navigatorKey.currentContext;
    if (!mounted || _shown != null || news.isEmpty || _outOfSight) return;
    if (ctx == null || !ctx.mounted) return;
    final device = news.first;
    _shown = device.deviceId;
    if (news.length > 1) {
      // After an update, or a long time off: one window for all of them.
      final removed = <String>{};
      final window = showKForm<void>(
        context: ctx,
        maxWidth: 520,
        builder: (_) => NewDevicesNews(
          devices: news,
          onRemove: (d) async {
            await widget.sync.unpair(d.deviceId);
            removed.add(d.deviceId);
          },
        ),
      );
      var told = await _told(news);
      await window;
      if (!told) {
        told = await _told([
          for (final d in news)
            if (!removed.contains(d.deviceId)) d,
        ]);
      }
      _shown = null;
      // Not kept: they are told of again at the next start.
      if (told && mounted) await _refresh();
      return;
    }
    final window = showKForm<bool>(
      context: ctx,
      maxWidth: 480,
      builder: (_) => NewDeviceNews(device: device),
    );
    var told = await _told(news);
    if (await window == false) {
      try {
        await widget.sync.unpair(device.deviceId);
        told = true;
      } catch (e) {
        // The news does not come again: a stranger must not stay unnoticed.
        if (ctx.mounted) {
          ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
            SnackBar(content: Text(devicesErrorText(ctx.l10n, e))),
          );
        }
      }
    } else if (!told) {
      told = await _told(news);
    }
    _shown = null;
    if (told && mounted) await _refresh();
  }

  bool get _outOfSight => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  /// The news is on the screen: a restart does not bring it again, also when
  /// nobody has pressed the button.
  Future<bool> _told(List<NewFamilyDevice> news) async {
    try {
      for (final d in news) {
        await widget.sync.newDeviceSeen(d.deviceId);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// After «Нет, не я»: what it may mean, and the way to throw a stranger
  /// out of the account.
  Future<void> _keptOut(FamilyJoinRequest request) async {
    final account = widget.account?.call();
    if (account == null || account.phase != AccountPhase.signedIn) return;
    if (request.accountDevice case final id?) {
      unawaited(account.signOutDevice(id));
    }
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    await showKForm<void>(
      context: ctx,
      maxWidth: 480,
      builder: (_) => KeptOutWindow(
        name: request.name,
        signOutOthers: account.signOutOthers,
      ),
    );
  }

  Future<void> _show(FamilyJoinRequest request) async {
    if (widget.navigatorKey.currentContext == null) return;
    _shown = request.ask;
    var answered = false, refused = false;
    final share = await widget.canShareSources();
    final ctx = widget.navigatorKey.currentContext;
    if (!mounted || ctx == null || !ctx.mounted) {
      _shown = null;
      return;
    }
    unawaited(
      showKForm<void>(
        context: ctx,
        maxWidth: 480,
        builder: (_) => FamilyJoinDialog(
          request: request,
          requests: _requests,
          canShareSources: share,
          profiles: widget.profiles,
          onAllow: (shareSources) async {
            answered = true;
            // Before the device is in: its first sync brings them.
            if (shareSources) {
              try {
                await widget.sync.shareSources();
              } catch (_) {
                // The device still gets in; the switch is in the source form.
              }
            }
            await widget.sync.joinAllow(request.id);
          },
          onDecline: () async {
            answered = refused = true;
            await widget.sync.joinDecline(request.id);
          },
        ),
      ).whenComplete(() async {
        (!answered && _restricted ? _seenByKid : _seen).add(request.ask);
        if (refused && mounted) await _keptOut(request);
        _shown = null;
        if (mounted) unawaited(_refresh());
      }),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// «Новое устройство: TV. Это вы?»: the device's name, kind and pictures,
/// «Нет, не я» (focused on a TV) and «Да, это я». Closes itself when the
/// request goes away (it ran out, or another device let it in).
class FamilyJoinDialog extends StatefulWidget {
  const FamilyJoinDialog({
    super.key,
    required this.request,
    required this.requests,
    required this.onAllow,
    required this.onDecline,
    this.canShareSources = false,
    this.profiles,
  });

  /// In a restricted profile the dialog only sends to a grown-up.
  final ProfileController? profiles;

  /// There are network sources to hand over: the switch is shown, on.
  final bool canShareSources;

  final FamilyJoinRequest request;

  /// The current requests: the dialog closes when [request] leaves.
  final ValueListenable<List<FamilyJoinRequest>> requests;

  /// «Разрешить»; true: with the sources and their passwords.
  final Future<void> Function(bool shareSources) onAllow;
  final Future<void> Function() onDecline;

  @override
  State<FamilyJoinDialog> createState() => _FamilyJoinDialogState();
}

class _FamilyJoinDialogState extends State<FamilyJoinDialog> {
  bool _busy = false;
  late bool _share = widget.canShareSources;
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    widget.requests.addListener(_onRequests);
    final left = widget.request.expiresAt.difference(DateTime.now());
    _expiry = Timer(left.isNegative ? Duration.zero : left, _close);
  }

  @override
  void dispose() {
    widget.requests.removeListener(_onRequests);
    _expiry?.cancel();
    super.dispose();
  }

  void _onRequests() {
    if (_busy) return;
    if (!widget.requests.value.any((r) => r.ask == widget.request.ask)) {
      _close();
    }
  }

  // Removes this dialog's own route even when another page or sheet was
  // opened over it (a notification tap, a remote input sheet), so a plain
  // pop() never closes the wrong screen.
  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else if (route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _answer(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } catch (_) {
      // Ran out meanwhile: nothing to do, the dialog closes.
    }
    _close();
  }

  @override
  Widget build(BuildContext context) {
    final profiles = widget.profiles;
    if (profiles == null) return _question(context);
    return ListenableBuilder(
      listenable: profiles,
      builder: (context, _) =>
          profiles.restricted ? _forGrownUps(context) : _question(context),
    );
  }

  Widget _forGrownUps(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('family-join-kid'),
      title: l.familyJoinKid,
      closes: false,
      main: FormAction(
        key: const ValueKey('family-join-kid-ok'),
        label: l.familyJoinOk,
        icon: Icons.check_rounded,
        autofocus: true,
        onPressed: _close,
      ),
      children: [FormNote(l.familyJoinKidBody)],
    );
  }

  Widget _question(BuildContext context) {
    final l = context.l10n;
    final r = widget.request;
    final button = FormFrame.sheetOf(context) || KDensity.of(context).isTv;
    return FormWindow(
      key: const ValueKey('family-join-dialog'),
      title: l.familyJoinNew(r.name),
      lead: r.pictures == null
          ? l.findDevicesSameCode
          : l.findDevicesSamePictures,
      locked: _busy,
      // A sheet has a cross that only closes; the answer «no» is a button
      // everywhere, and the remote starts there.
      cancelKey: ValueKey(button ? 'family-join-close' : 'family-join-decline'),
      cancelLabel: button ? l.networkClose : l.familyJoinNo,
      onCancel: button ? _close : () => _answer(widget.onDecline),
      other: !button
          ? null
          : KButton(
              key: const ValueKey('family-join-decline'),
              label: l.familyJoinNo,
              tall: true,
              autofocus: true,
              onPressed: _busy ? null : () => _answer(widget.onDecline),
            ),
      main: FormAction(
        key: const ValueKey('family-join-allow'),
        label: l.familyJoinYes,
        icon: Icons.check_rounded,
        busy: _busy,
        onPressed: () => _answer(() => widget.onAllow(_share)),
      ),
      children: [
        DevicePath(
          maxWidth: 300,
          semanticLabel: familyJoinKindName(l, r.kind),
          from: DeviceArt(kind: r.kind, height: 76, lit: _busy),
          to: DeviceArt(kind: thisDeviceKind(context), height: 76),
          state: _busy ? PathState.busy : PathState.idle,
        ),
        const SizedBox(height: 18),
        if (r.pictures case final p?)
          Center(
            child: JoinPictures(p, key: const ValueKey('family-join-pictures')),
          )
        else
          CodePlate(r.shortCode, textKey: const ValueKey('family-join-code')),
        const SizedBox(height: 16),
        if (r.duplicateName)
          FormNote(
            l.familyJoinRequestDuplicate,
            icon: Icons.warning_amber_rounded,
          ),
        if (widget.canShareSources)
          ShareSourcesSwitch(
            value: _share,
            onChanged: _busy ? null : (v) => setState(() => _share = v),
          ),
      ],
    );
  }
}

/// «Не впустили»: who might have asked, and what to do then.
class KeptOutWindow extends StatefulWidget {
  const KeptOutWindow({
    super.key,
    required this.name,
    required this.signOutOthers,
  });

  final String name;

  final Future<bool> Function() signOutOthers;

  @override
  State<KeptOutWindow> createState() => _KeptOutWindowState();
}

class _KeptOutWindowState extends State<KeptOutWindow> {
  bool _busy = false;

  Future<void> _signOutOthers() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    final ok = await widget.signOutOthers();
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok ? l.familyJoinSignedOutOthers : l.familyJoinSignOutFailed,
          ),
        ),
      );
    if (!mounted) return;
    if (ok) return Navigator.of(context).pop();
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('family-kept-out'),
      title: l.familyJoinKeptOut(widget.name),
      closes: false,
      locked: _busy,
      other: KButton(
        key: const ValueKey('family-sign-out-others'),
        tall: true,
        label: l.familyJoinSignOutOthers,
        onPressed: _busy ? null : _signOutOthers,
      ),
      main: FormAction(
        key: const ValueKey('family-kept-out-ok'),
        label: l.familyJoinOk,
        icon: Icons.check_rounded,
        autofocus: true,
        onPressed: _busy ? null : () => Navigator.of(context).pop(),
      ),
      children: [FormNote(l.familyJoinKeptOutBody)],
    );
  }
}

/// Who let a new device in: the account itself, or a person on another device.
String _letIn(AppLocalizations l, String by) =>
    isPlusAccount(by) ? l.familyJoinedNewsAccount : l.familyJoinedNewsBy(by);

/// ««Phone» теперь среди ваших устройств». Pops false for «Это не я».
class NewDeviceNews extends StatelessWidget {
  const NewDeviceNews({super.key, required this.device});

  final NewFamilyDevice device;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('family-new-device'),
      title: l.familyJoinedNews(device.name),
      lead: switch (device.letInBy) {
        final by? => _letIn(l, by),
        null => null,
      },
      closes: false,
      other: KButton(
        key: const ValueKey('family-new-device-not-me'),
        tall: true,
        label: l.familyJoinedNotMe,
        onPressed: () async {
          final sure = await _notMine(context, device);
          if (sure && context.mounted) Navigator.of(context).pop(false);
        },
      ),
      main: FormAction(
        key: const ValueKey('family-new-device-ok'),
        label: l.familyJoinOk,
        icon: Icons.check_rounded,
        autofocus: true,
        onPressed: () => Navigator.of(context).pop(true),
      ),
      children: [
        DevicePath(
          maxWidth: 300,
          semanticLabel: familyJoinKindName(l, device.kind),
          from: DeviceArt(kind: device.kind, height: 76),
          to: DeviceArt(kind: thisDeviceKind(context), height: 76),
          state: PathState.open,
        ),
        const SizedBox(height: 18),
      ],
    );
  }
}

/// «Это не я»: asks before [device] leaves the family.
Future<bool> _notMine(BuildContext context, NewFamilyDevice device) {
  final l = context.l10n;
  return confirmDestructive(
    context,
    title: l.devicesUnpairTitle(device.name),
    message: l.devicesUnpairBody(device.name),
    confirmLabel: l.devicesUnpair,
    confirmKey: const ValueKey('family-new-device-remove'),
  );
}

/// [NewDeviceNews] of several devices at once (BUG-706): a window for each
/// of them, one after another, is what people close without reading.
class NewDevicesNews extends StatefulWidget {
  const NewDevicesNews({
    super.key,
    required this.devices,
    required this.onRemove,
  });

  final List<NewFamilyDevice> devices;

  /// «Это не я», confirmed: the device leaves the family.
  final Future<void> Function(NewFamilyDevice device) onRemove;

  @override
  State<NewDevicesNews> createState() => _NewDevicesNewsState();
}

class _NewDevicesNewsState extends State<NewDevicesNews> {
  late final _left = [...widget.devices];
  final _busy = <String>{};

  Future<void> _remove(NewFamilyDevice device) async {
    if (!await _notMine(context, device) || !mounted) return;
    setState(() => _busy.add(device.deviceId));
    try {
      await widget.onRemove(device);
      if (!mounted) return;
      setState(() => _left.remove(device));
      if (_left.isEmpty) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(devicesErrorText(context.l10n, e))),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(device.deviceId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('family-new-devices'),
      title: l.familyJoinedNewsMany(widget.devices.length),
      closes: false,
      locked: _busy.isNotEmpty,
      main: FormAction(
        key: const ValueKey('family-new-device-ok'),
        label: l.familyJoinOk,
        icon: Icons.check_rounded,
        autofocus: true,
        onPressed: _busy.isNotEmpty ? null : () => Navigator.of(context).pop(),
      ),
      children: [
        for (final d in _left)
          Padding(
            key: ValueKey(d.deviceId),
            padding: const EdgeInsets.only(bottom: 14),
            child: Row(
              children: [
                SizedBox(
                  width: 56,
                  child: Center(child: DeviceArt(kind: d.kind, height: 36)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.name,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text(switch (d.letInBy) {
                        final by? => _letIn(l, by),
                        null => familyJoinKindName(l, d.kind),
                      }, style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                KButton(
                  key: ValueKey('family-not-me-${d.deviceId}'),
                  label: l.familyJoinedNotMe,
                  onPressed: _busy.isNotEmpty ? null : () => _remove(d),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// «Передать источники и пароли»: on unless the user turns it off, so the
/// library of the new device is not empty (owner, 2026-12-16).
class ShareSourcesSwitch extends StatelessWidget {
  const ShareSourcesSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormSwitch(
      key: const ValueKey('family-share-sources'),
      value: value,
      title: l.familyShareSources,
      detail: l.familyShareSourcesHint,
      onChanged: onChanged,
    );
  }
}

/// Whether [manager] has network sources a paired device can take over.
Future<bool> hasShareableSources(SourceManager manager) async {
  if (!manager.canSync) return false;
  try {
    return (await manager.list()).any(
      (s) => const {
        SourceType.smb,
        SourceType.webdav,
        SourceType.subsonic,
      }.contains(s.type),
    );
  } catch (_) {
    return false;
  }
}

// ----------------------------------------------------------- new device

enum _Stage { offer, waiting, expired, failed, done }

/// The new device's card: «Присоединиться к вашим устройствам?» while it
/// sees a family on the LAN, then the code to compare while it waits for
/// «Разрешить», then «Готово». Hidden where sync cannot run, once this
/// device is paired, and while no family is in sight.
class FamilyJoinOffer extends StatefulWidget {
  const FamilyJoinOffer({
    super.key,
    this.gapAfter = 0,
    this.onJoined,
    this.onWatch,
    this.onLater,
    this.onOffer,
    this.main = false,
    this.art = true,
    this.poll = const Duration(seconds: 3),
  });

  /// The main action of its page: white. On Home and on the first page the
  /// white one is the film's or «Start» (DSN-054).
  final bool main;

  /// The two devices and the way between them. False on a phone's first
  /// page: it has a picture of its own, and all of it fits the screen.
  final bool art;

  /// Space under the card while it shows.
  final double gapAfter;

  /// After joining.
  final VoidCallback? onJoined;

  /// «Смотреть» once this device is let in (SUB-043, BUG-495): the first run
  /// ends.
  final VoidCallback? onWatch;

  /// «Не сейчас» next to «Присоединиться» (BUG-072, the Home banner); no
  /// button without it.
  final VoidCallback? onLater;

  /// Told whether there is somebody to join, each time that changes.
  final ValueChanged<bool>? onOffer;

  /// How often it looks for families.
  final Duration poll;

  @override
  State<FamilyJoinOffer> createState() => _FamilyJoinOfferState();
}

class _FamilyJoinOfferState extends State<FamilyJoinOffer> {
  DeviceSync? _sync;
  Timer? _timer;
  List<NearbyFamily> _families = const [];
  FamilyJoinAsk? _ask;

  /// Who was asked last.
  NearbyFamily? _askedOf;

  /// The short code once a trusted device answered (BUG-043).
  String? _code;
  List<int>? _pictures;
  String? _joinedName;
  var _stage = _Stage.offer;
  bool _disposed = false;

  /// The card has just pushed the page aside: a finger on its way to a button
  /// that stood here would ask a device to let this one in (BUG-499).
  bool _fresh = false;
  Timer? _settle;
  static const _settling = Duration(milliseconds: 600);

  /// One wait for «Разрешить» before it starts again.
  static const _round = Duration(seconds: 4);

  /// A wait while the short code is not known yet.
  static const _firstRound = Duration(milliseconds: 500);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sync != null) return;
    final sync = _sync = Services.read(context).sync;
    if (!sync.available || sync.paired) return;
    unawaited(_look());
    _timer = Timer.periodic(widget.poll, (_) => unawaited(_look()));
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _settle?.cancel();
    if (_stage == _Stage.waiting) unawaited(_sync?.joinAskCancel());
    super.dispose();
  }

  Future<void> _look() async {
    final sync = _sync;
    if (sync == null || _stage != _Stage.offer) return;
    // BUG-072: hashed marks of this device's sources, for «тот же источник».
    final manager = Services.read(context).sourceManager;
    await shareSourceMarks(sync, () => networkSourceAddresses(manager));
    if (_disposed || _stage != _Stage.offer) return;
    List<NearbyFamily> list;
    try {
      list = await sync.familiesNearby();
      // The person's own (the same account) come before the neighbours'.
      final own = list.where((f) => f.own).toList();
      if (own.isNotEmpty) list = own;
    } catch (_) {
      list = const [];
    }
    if (_disposed || _stage != _Stage.offer) return;
    if (sync.paired) {
      _timer?.cancel();
      list = const [];
    }
    String key(List<NearbyFamily> l) => l
        .map((f) => '${f.familyId}:${f.devices.join(',')}:${f.sharedSources}')
        .join(';');
    if (key(list) == key(_families)) return;
    setState(() {
      _fresh = _families.isEmpty && list.isNotEmpty;
      _families = list;
    });
    if (_fresh) {
      _settle?.cancel();
      _settle = Timer(_settling, () => setState(() => _fresh = false));
    }
    widget.onOffer?.call(list.isNotEmpty);
  }

  /// The same account on both sides: the page of the search does the rest.
  Future<void> _find() async {
    final account = _ownAccount();
    if (account == null) return;
    await openFindDevices(
      context,
      account: account,
      cloudSync: sharedCloudSyncController(_sync!, account),
      onWatch: widget.onWatch,
    );
    if (_disposed) return;
    if (_sync!.paired) widget.onJoined?.call();
    unawaited(_look());
  }

  AccountController? _ownAccount() {
    if (!kinolunePlusLaunched && !kinolunePlusActive) return null;
    final account = sharedAccountController(Services.read(context).secureStore);
    return account.phase == AccountPhase.signedIn ? account : null;
  }

  Future<void> _join(NearbyFamily family) async {
    final sync = _sync!;
    if (family.own && _ownAccount() != null) return _find();
    _askedOf = family;
    try {
      final ask = await sync.joinAsk(family.familyId);
      if (_disposed) return;
      setState(() {
        _ask = ask;
        _code = ask.shortCode;
        _stage = _Stage.waiting;
      });
    } on SyncException {
      if (!_disposed) setState(() => _stage = _Stage.failed);
      return;
    }
    while (!_disposed && _stage == _Stage.waiting) {
      final SyncDevice? device;
      try {
        // BUG-043: the code comes once a trusted device answered; until
        // then look again soon.
        final code = _code ?? sync.joinAskCode();
        final pictures = sync.joinAskPictures();
        if (code != _code || (_pictures == null) != (pictures == null)) {
          setState(() {
            _code = code;
            _pictures = pictures;
          });
        }
        device = await sync.joinAskWait(code == null ? _firstRound : _round);
      } on SyncException catch (e) {
        if (_disposed) return;
        setState(
          () => _stage = e.code == SyncErrorCode.expired
              ? _Stage.expired
              : _Stage.failed,
        );
        return;
      }
      if (_disposed) return;
      if (device != null) {
        setState(() {
          _joinedName = device!.name;
          _stage = _Stage.done;
        });
        _timer?.cancel();
        widget.onJoined?.call();
        // BUG-495: the first run is over, there is something to watch.
        if (widget.onWatch case final watch? when mounted) {
          await openJoined(context, onWatch: watch);
          // «Это не моё» there: the offer comes back.
          if (!_disposed && !sync.paired) {
            _timer = Timer.periodic(widget.poll, (_) => unawaited(_look()));
            await _cancel();
          }
        }
        return;
      }
    }
  }

  /// «Запросить снова»: the same devices are asked at once, no second press.
  Future<void> _askAgain() async {
    final family = _askedOf;
    await _cancel();
    if (_disposed || family == null || _sync!.paired) return;
    await _join(family);
  }

  Future<void> _cancel() async {
    await _sync?.joinAskCancel();
    if (_disposed) return;
    setState(() {
      _ask = null;
      _code = null;
      _pictures = null;
      _stage = _Stage.offer;
    });
    unawaited(_look());
  }

  @override
  Widget build(BuildContext context) {
    final card = switch (_stage) {
      _Stage.offer => _families.isEmpty ? null : _offer(context),
      _Stage.waiting => _waiting(context),
      _Stage.expired || _Stage.failed => _retry(context),
      _Stage.done => _done(context),
    };
    // UI-059: the card shows up once a family is in sight; the slot keeps
    // its place for screen readers on Linux (Orca).
    return StableSemanticsSlot(
      phase: card == null
          ? null
          : _stage == _Stage.offer
          ? 'offer:${_families.map((f) => f.familyId).join(',')}'
          : _stage,
      child: card == null
          ? const SizedBox.shrink()
          : Padding(
              padding: EdgeInsets.only(bottom: widget.gapAfter),
              child: KPanel(
                key: const ValueKey('family-join-offer'),
                borderRadius: BorderRadius.circular(
                  KDensity.of(context).panelRadius,
                ),
                padding: const EdgeInsets.all(18),
                child: LayoutBuilder(
                  builder: (context, box) {
                    if (!widget.art) return card;
                    final large =
                        MediaQuery.textScalerOf(context).scale(10) / 10;
                    // Both devices and the way between them beside the words
                    // where there is room, above them on a phone.
                    if (box.maxWidth / large < 520) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: SizedBox(width: 210, child: _art(context)),
                          ),
                          const SizedBox(height: 16),
                          card,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        SizedBox(width: 220, child: _art(context)),
                        const SizedBox(width: 28),
                        Expanded(child: card),
                      ],
                    );
                  },
                ),
              ),
            ),
    );
  }

  Widget _art(BuildContext context) {
    final here = thisDeviceKind(context);
    final done = _stage == _Stage.done;
    return DevicePath(
      from: DeviceArt(kind: here, height: 60),
      to: DeviceArt(
        kind: here == SyncDeviceKind.tv
            ? SyncDeviceKind.phone
            : SyncDeviceKind.tv,
        height: 60,
        lit: done,
      ),
      state: switch (_stage) {
        _Stage.offer => PathState.idle,
        _Stage.waiting => PathState.busy,
        _Stage.done => PathState.open,
        _ => PathState.broken,
      },
    );
  }

  String _names(List<String> names) => names.map((n) => '«$n»').join(', ');

  Widget _offer(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.familyJoinOfferTitle, style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          // One text for all (BUG-157); the names are in the rows then.
          _families.length == 1
              ? l.familyJoinOfferBody(_names(_families.single.devices))
              : l.familyJoinOfferBodyMany,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: KColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        ShiftGuard(
          revision: _families.map((f) => f.familyId).join(','),
          child: _families.length == 1 ? _single(context) : _rows(context),
        ),
      ],
    );
  }

  Widget _sameSource(BuildContext context, NearbyFamily f) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      key: ValueKey('family-join-same-source-${f.familyId}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.folder_shared, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            context.l10n.familyJoinOfferSameSource,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    ),
  );

  Widget _joinButton(BuildContext context, NearbyFamily f) => KButton(
    key: ValueKey('family-join-${f.familyId}'),
    label: context.l10n.familyJoinOfferAction,
    icon: Icons.group_add,
    primary: widget.main && _families.length == 1,
    onPressed: () {
      if (!_fresh) unawaited(_join(f));
    },
  );

  Widget? _laterButton(BuildContext context) => widget.onLater == null
      ? null
      : KButton(
          key: const ValueKey('family-join-later'),
          label: context.l10n.familyJoinOfferLater,
          icon: Icons.close,
          onPressed: widget.onLater,
        );

  Widget _single(BuildContext context) {
    final f = _families.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (f.sharedSources > 0) _sameSource(context, f),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [_joinButton(context, f), ?_laterButton(context)],
        ),
      ],
    );
  }

  /// Several nearby: a row for each, the name and its button.
  Widget _rows(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final f in _families) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  f.devices.join(', '),
                  style: theme.textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 12),
              _joinButton(context, f),
            ],
          ),
          const SizedBox(height: 10),
          if (f.sharedSources > 0) _sameSource(context, f),
        ],
        ?_laterButton(context),
      ],
    );
  }

  Widget _waiting(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final ask = _ask!;
    final family = _families
        .where((f) => f.familyId == ask.familyId)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.familyJoinWaitingTitle, style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          l.familyJoinWaitingBody(family?.devices.join(', ') ?? ''),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: KColors.textSecondary,
          ),
        ),
        if (_pictures case final p?) ...[
          const SizedBox(height: 14),
          JoinPictures(p, key: const ValueKey('family-join-my-pictures')),
        ] else if (_code case final code?) ...[
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Semantics(
              label: l.familyJoinCode(code),
              excludeSemantics: true,
              child: CodePlate(
                code,
                textKey: const ValueKey('family-join-my-code'),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        KButton(label: l.commonCancel, onPressed: _cancel),
      ],
    );
  }

  Widget _retry(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _stage == _Stage.expired ? l.familyJoinExpired : l.familyJoinFailed,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        KButton(
          key: const ValueKey('family-join-retry'),
          label: l.familyJoinRetry,
          onPressed: _askAgain,
        ),
      ],
    );
  }

  Widget _done(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Column(
      key: const ValueKey('family-join-done'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.familyJoinDoneTitle(_joinedName ?? ''),
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          l.familyJoinDoneBody,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: KColors.textSecondary,
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------ home banner

/// BUG-072: the offer to join the user's other devices on Home, so merging
/// is not something to look for in the settings. Shows while this device is
/// not in a family and sees one on the LAN; «Не сейчас» hides it for a week.
class HomeFamilyBanner extends StatefulWidget {
  const HomeFamilyBanner({super.key});

  /// How long «Не сейчас» keeps it hidden.
  static const snooze = Duration(days: 7);

  @override
  State<HomeFamilyBanner> createState() => _HomeFamilyBannerState();
}

class _HomeFamilyBannerState extends State<HomeFamilyBanner> {
  /// Null until the snooze was read.
  bool? _hidden;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hidden != null) return;
    _hidden = true;
    final services = Services.read(context);
    final sync = services.sync;
    if (!sync.available || sync.paired) return;
    unawaited(() async {
      final until = int.tryParse(
        await services.preferences.read(Preferences.familyOfferSnoozedUntil) ??
            '',
      );
      final now = services.clock().millisecondsSinceEpoch;
      if (!mounted) return;
      if (until == null || until <= now) setState(() => _hidden = false);
    }());
  }

  void _later() {
    final services = Services.read(context);
    final until = services.clock().add(HomeFamilyBanner.snooze);
    unawaited(
      services.preferences.write(
        Preferences.familyOfferSnoozedUntil,
        '${until.millisecondsSinceEpoch}',
      ),
    );
    setState(() => _hidden = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_hidden ?? true) return const SizedBox.shrink();
    final d = KDensity.of(context);
    return PadUnlessEmpty(
      key: const ValueKey('home-family-banner'),
      padding: EdgeInsets.fromLTRB(d.pageInsets.left, 8, d.pageInsets.right, 8),
      child: FamilyJoinOffer(onLater: _later),
    );
  }
}
