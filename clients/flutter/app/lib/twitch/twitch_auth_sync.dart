// SPDX-License-Identifier: MPL-2.0
//
// TWI-045: the Twitch sign-in on all of the user's paired devices. A
// sign-in (or a token refresh) on one device reaches the others over the
// family sync, sealed with the family key (ADR-0205); Settings → Devices
// shows where it is active and signs out on a chosen device or on all.
//
// Free and local: only the user's own devices, never our servers. Dart
// never sees a token: the core hands out ids and logins only.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' as core;

import '../sync/device_sync.dart';

/// One family device and whether Twitch is signed in there.
@immutable
class TwitchDeviceSignIn {
  const TwitchDeviceSignIn({required this.deviceId, required this.active});

  /// Sync device id ([SyncDevice.id]).
  final String deviceId;
  final bool active;
}

/// The shared sign-in as this device sees it.
@immutable
class TwitchSharedState {
  const TwitchSharedState({
    this.login,
    this.userId,
    this.signedInHere = false,
    this.offHere = false,
    this.shared = false,
    this.devices = const [],
    this.removedDeviceMaySignIn = false,
    this.removedDeviceTookSignIn = false,
  });

  /// Login of the shared account, if signed in anywhere.
  final String? login;

  /// Twitch id of the same account.
  final String? userId;
  final bool signedInHere;

  /// "Signed out on this device": the family's sign-in is not taken here
  /// until the user signs in here again.
  final bool offHere;

  /// The device has a family, so the sign-in is shared.
  final bool shared;
  final List<TwitchDeviceSignIn> devices;

  /// BUG-045: after a device was removed from the family, its copy of the
  /// sign-in may go on working; Devices says how to end it.
  final bool removedDeviceMaySignIn;

  /// The removed device was the first to refresh: "Sign out on all devices"
  /// does not reach it, only the settings of Twitch do.
  final bool removedDeviceTookSignIn;

  /// Whether Twitch is signed in on [deviceId].
  bool activeOn(String deviceId) =>
      devices.any((d) => d.deviceId == deviceId && d.active);

  /// Anything worth showing in Devices. The warning also without a family:
  /// the device removed was the last other one.
  bool get visible =>
      removedDeviceMaySignIn ||
      shared && (login != null || devices.any((d) => d.active));
}

/// The family sync of the Twitch sign-in.
abstract class TwitchAuthSync {
  /// The current state; changes after every sync round and action.
  ValueListenable<TwitchSharedState> get state;

  /// Applies what the family decided (take a newer pair, delete the copy).
  Future<void> reconcile();

  /// "Sign out on this device": the others stay signed in.
  Future<void> signOutHere();

  /// "Sign out" on [deviceId] from Devices.
  Future<void> signOutDevice(String deviceId);

  /// "Sign out on all devices": revokes the token at Twitch.
  Future<void> signOutEverywhere();

  /// The user has disconnected Kinolune in the settings of Twitch: the
  /// warning about the removed device goes.
  Future<void> removedDeviceDisconnected();

  void dispose();
}

/// The app's family sign-in, once Twitch and sync are open (main.dart);
/// null without a Twitch client id or without sync. Settings → Devices
/// reads it.
final ValueNotifier<TwitchAuthSync?> twitchAuthSync = ValueNotifier(null);

/// [TwitchAuthSync] on the Rust core (`CoreTwitchAuthSync`).
class CoreTwitchAuthSyncService implements TwitchAuthSync {
  /// [first] is the state read before: the core may wait for a sync round
  /// that is being written, so it is never asked on this thread (BUG-735).
  @visibleForTesting
  CoreTwitchAuthSyncService.of(
    this._core,
    Stream<SyncEvent>? events, {
    required core.CoreTwitchSharedState first,
  }) {
    _state.value = _of(first);
    _sub = events?.listen((e) {
      switch (e.kind) {
        // A sync round brought ops; pairing changed the family.
        case SyncEventKind.libraryChanged ||
            SyncEventKind.devicesChanged ||
            SyncEventKind.paired:
          _schedule();
        default:
      }
    });
    _schedule();
  }

  /// Connects the Twitch sign-in of [twitch] with the family sync of
  /// [library]; [events] are the sync service's events.
  static Future<CoreTwitchAuthSyncService> open({
    required core.CoreLibrary library,
    required core.CoreTwitch twitch,
    Stream<SyncEvent>? events,
  }) async {
    final c = await core.CoreTwitchAuthSync.open(
      library_: library,
      twitch: twitch,
    );
    return CoreTwitchAuthSyncService.of(c, events, first: await c.state());
  }

  final core.CoreTwitchAuthSync _core;
  final _state = ValueNotifier(const TwitchSharedState());
  StreamSubscription<SyncEvent>? _sub;
  Timer? _debounce;

  /// BUG-045: a pair that could not be rotated (no network) must not wait
  /// for the next change in the family.
  @visibleForTesting
  static const firstRetry = Duration(minutes: 1);
  static const _lastRetry = Duration(minutes: 30);
  Duration _retry = firstRetry;
  bool _disposed = false;

  @override
  ValueListenable<TwitchSharedState> get state => _state;

  static TwitchSharedState _of(core.CoreTwitchSharedState s) =>
      TwitchSharedState(
        login: s.login,
        userId: s.userId,
        signedInHere: s.signedInHere,
        offHere: s.offHere,
        shared: s.shared,
        devices: [
          for (final d in s.devices)
            TwitchDeviceSignIn(deviceId: d.deviceId, active: d.active),
        ],
        removedDeviceMaySignIn: s.removedDeviceMaySignIn,
        removedDeviceTookSignIn: s.removedDeviceTookSignIn,
      );

  void _schedule([Duration after = const Duration(milliseconds: 400)]) {
    if (_disposed) return;
    _debounce?.cancel();
    _debounce = Timer(after, reconcile);
  }

  /// False: it failed.
  Future<bool> _run(Future<core.CoreTwitchSharedState> Function() f) async {
    try {
      final s = await f();
      if (_disposed) return true;
      // BUG-108: what the round did with the shared sign-in (ids and
      // words only, never a token), to see why a pair did not arrive.
      if (s.note case final note?) debugPrint('Twitch family sign-in: $note');
      _state.value = _of(s);
      return true;
    } on core.TwitchAuthSyncError catch (e) {
      // Never a token in the message (the core redacts).
      debugPrint('Twitch family sign-in: ${e.code}');
      if (_disposed) return false;
      final s = await _core.state();
      if (!_disposed) _state.value = _of(s);
      return false;
    }
  }

  @override
  Future<void> reconcile() async {
    if (await _run(_core.reconcile)) {
      _retry = firstRetry;
      return;
    }
    // An event that came meanwhile has set a sooner one.
    if (_debounce?.isActive ?? false) return;
    _schedule(_retry);
    _retry *= 2;
    if (_retry > _lastRetry) _retry = _lastRetry;
  }

  @override
  Future<void> signOutHere() => _run(_core.signOutHere);

  @override
  Future<void> signOutDevice(String deviceId) =>
      _run(() => _core.signOutDevice(deviceId: deviceId));

  @override
  Future<void> signOutEverywhere() => _run(_core.signOutEverywhere);

  @override
  Future<void> removedDeviceDisconnected() =>
      _run(_core.removedDeviceDisconnected);

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    unawaited(_sub?.cancel());
    _state.dispose();
  }
}

/// An in-memory family for tests and the demo: [thisDevice] and the
/// others in [devices].
class FakeTwitchAuthSync implements TwitchAuthSync {
  FakeTwitchAuthSync({
    required this.thisDevice,
    String? login = 'kinolune_demo',
    Map<String, bool> devices = const {},
    this.removedDeviceMaySignIn = false,
    this.removedDeviceTookSignIn = false,
  }) : _devices = Map.of(devices) {
    _login = login;
    _publish();
  }

  final String thisDevice;

  /// What [TwitchSharedState.removedDeviceMaySignIn] says until "sign out
  /// on all devices".
  bool removedDeviceMaySignIn;

  /// What [TwitchSharedState.removedDeviceTookSignIn] says until
  /// [removedDeviceDisconnected].
  bool removedDeviceTookSignIn;
  String? _login;
  final Map<String, bool> _devices;
  bool _offHere = false;

  /// Actions in order, for tests: `here`, `device:<id>`, `everywhere`.
  final List<String> actions = [];
  final _state = ValueNotifier(const TwitchSharedState());

  @override
  ValueListenable<TwitchSharedState> get state => _state;

  void _publish() {
    _state.value = TwitchSharedState(
      login: _login,
      userId: _login == null ? null : 'demo-user',
      signedInHere: _devices[thisDevice] ?? false,
      offHere: _offHere,
      shared: true,
      devices: [
        for (final e in _devices.entries)
          TwitchDeviceSignIn(
            deviceId: e.key,
            active: _login != null && e.value,
          ),
      ],
      removedDeviceMaySignIn: removedDeviceMaySignIn || removedDeviceTookSignIn,
      removedDeviceTookSignIn: removedDeviceTookSignIn,
    );
  }

  @override
  Future<void> reconcile() async => _publish();

  @override
  Future<void> signOutHere() async {
    actions.add('here');
    _offHere = true;
    _devices[thisDevice] = false;
    _publish();
  }

  @override
  Future<void> signOutDevice(String deviceId) async {
    if (deviceId == thisDevice) return signOutHere();
    actions.add('device:$deviceId');
    _devices[deviceId] = false;
    _publish();
  }

  @override
  Future<void> signOutEverywhere() async {
    actions.add('everywhere');
    _login = null;
    removedDeviceMaySignIn = false;
    _devices.updateAll((_, _) => false);
    _publish();
  }

  @override
  Future<void> removedDeviceDisconnected() async {
    actions.add('disconnected');
    removedDeviceMaySignIn = false;
    removedDeviceTookSignIn = false;
    _publish();
  }

  @override
  void dispose() => _state.dispose();
}
