// SPDX-License-Identifier: MPL-2.0
//
// BUG-410: «Настройки → Аккаунт → Мои устройства». Where the account is
// signed in: what each device is and when it was seen last, this one first
// and marked. A lost one is signed out by itself, or everything at once,
// this device too. Without the internet nothing changes and the page says
// so.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart' show Services;
import '../sources/source_text.dart' show formatAgo;
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart';
import 'account_backend.dart';
import 'account_controller.dart';

/// The name of a platform as its maker writes it; null for one we do not
/// know.
String? accountPlatformName(String? platform) =>
    switch (platform?.toLowerCase()) {
      'android' => 'Android',
      'android_tv' || 'android-tv' => 'Android TV',
      'ios' => 'iPhone, iPad',
      'ipados' => 'iPad',
      'tvos' => 'Apple TV',
      'macos' => 'Mac',
      'windows' => 'Windows',
      'linux' => 'Linux',
      _ => null,
    };

IconData _picture(String? platform) => switch (platform?.toLowerCase()) {
  'android' || 'ios' => Icons.smartphone_rounded,
  'ipados' => Icons.tablet_mac_rounded,
  'tvos' || 'android_tv' || 'android-tv' => Icons.tv_rounded,
  'macos' || 'windows' || 'linux' => Icons.computer_rounded,
  _ => Icons.devices_rounded,
};

class AccountDevicesScreen extends StatefulWidget {
  const AccountDevicesScreen({super.key, required this.controller, this.now});

  final AccountController controller;

  /// The clock (tests).
  final DateTime Function()? now;

  @override
  State<AccountDevicesScreen> createState() => _AccountDevicesScreenState();
}

class _AccountDevicesScreenState extends State<AccountDevicesScreen> {
  List<AccountDevice>? _devices;
  bool _failed = false;
  bool _busy = false;

  AccountController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final got = await _c.accountDevices();
    if (!mounted) return;
    // The sign-in ended meanwhile: the page of the account says it.
    if (!_c.knowsDevices) return Navigator.of(context).pop();
    setState(() {
      _failed = got == null;
      if (got == null) return;
      final me = _c.deviceId;
      _devices = [
        ...got.where((d) => d.id == me),
        ...got.where((d) => d.id != me),
      ];
    });
  }

  void _say(String text) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));

  /// The account knows only the kind of a device; this one knows its name.
  String _name(AccountDevice d) {
    final own = d.id != _c.deviceId
        ? null
        : Services.maybeOf(context)?.sync
              .devices()
              .where((s) => s.thisDevice)
              .firstOrNull
              ?.name
              .trim();
    if (own != null && own.isNotEmpty) return own;
    return accountPlatformName(d.platform) ??
        context.l10n.accountDevicesUnknown;
  }

  Future<void> _signOut(AccountDevice d) async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: l.accountDevicesSignOutTitle(_name(d)),
      message: l.accountDevicesSignOutConfirm,
      confirmLabel: l.accountDevicesSignOut,
      confirmKey: const ValueKey('account-device-confirm'),
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final done = await _c.signOutDevice(d.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!done) _say(l.accountDevicesSignOutFailed);
    await _load();
  }

  Future<void> _everywhere() async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: l.accountEverywhere,
      message: l.accountEverywhereConfirm,
      confirmLabel: l.accountEverywhere,
      confirmKey: const ValueKey('account-everywhere-confirm'),
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final done = await _c.signOutEverywhere();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!_c.knowsDevices) return Navigator.of(context).pop();
    if (!done) _say(l.accountEverywhereFailed);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final devices = _devices;
    final now = (widget.now ?? DateTime.now)();
    final Widget body;
    if (_failed && devices == null) {
      body = SliverToBoxAdapter(
        child: WorkFailed(
          text: l.accountDevicesFailed,
          action: KButton(
            key: const ValueKey('account-devices-retry'),
            autofocus: d.isTv,
            icon: Icons.refresh_rounded,
            label: l.commonScreenErrorRetry,
            onPressed: _load,
          ),
        ),
      );
    } else if (devices == null) {
      body = const SliverToBoxAdapter(child: WorkWaiting(rows: 3));
    } else {
      body = SliverList.list(
        children: [
          if (devices.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                l.accountDevicesEmpty,
                style: rowDetailStyle(context),
              ),
            ),
          for (final (i, x) in devices.indexed)
            ThingRow(
              key: ValueKey('account-device-${x.id}'),
              autofocus: d.isTv && i == 0,
              picture: ThingPicture(icon: _picture(x.platform)),
              title: _name(x),
              detail: [
                if (x.id == _c.deviceId) l.accountDevicesThis,
                if (x.lastSeen case final at? when x.id != _c.deviceId)
                  l.accountDevicesSeen(formatAgo(l, at, now: now)),
              ].join(' · '),
              onTap: d.isTv && x.id != _c.deviceId && !_busy
                  ? () => unawaited(_signOut(x))
                  : null,
              actions: d.isTv || x.id == _c.deviceId
                  ? const []
                  : [
                      RowButton(
                        key: ValueKey('account-device-out-${x.id}'),
                        icon: Icons.logout_rounded,
                        label: l.accountDevicesSignOut,
                        onPressed: _busy ? null : () => _signOut(x),
                      ),
                    ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 20, 12, 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('account-everywhere'),
                destructive: true,
                icon: Icons.logout_rounded,
                label: l.accountEverywhere,
                onPressed: _busy ? null : _everywhere,
              ),
            ),
          ),
        ],
      );
    }
    return WorkPage(
      key: const ValueKey('account-devices-page'),
      title: l.accountDevicesTitle,
      slivers: [body],
    );
  }
}
