// SPDX-License-Identifier: MPL-2.0
//
// The state behind the network icon on Home and its panel (DIST-032): the
// latest [NetworkSnapshot], kept fresh by the system's change signals and
// a slow poll, and the actions of the panel. Hidden (`visible == false`)
// when the system has no NetworkManager or no Wi-Fi adapter.

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'network_backend.dart';
import 'uplink_probe.dart';

class NetworkController extends ChangeNotifier {
  NetworkController(
    this.backend, {
    this.poll = const Duration(seconds: 20),
    this.panelPoll = const Duration(seconds: 4),
    this.scanSettle = const Duration(milliseconds: 1500),
    this.uplink,
    this.uplinkPoll = const Duration(seconds: 5),
  });

  final NetworkBackend backend;

  /// How often the state is re-read with the panel closed and open.
  final Duration poll;
  final Duration panelPoll;

  /// How long scan results take to come in.
  final Duration scanSettle;

  /// BUG-070: finds a link NetworkManager does not manage (the routing
  /// table); null: NetworkManager's word is final (tests, demo).
  final Uplink? Function()? uplink;

  /// How often [uplink] is read again while NetworkManager has no
  /// connection: NetworkManager signals nothing about links it does not
  /// manage, and a pulled cable should show within seconds.
  final Duration uplinkPoll;

  NetworkSnapshot _snapshot = NetworkSnapshot.unavailable;
  NetworkSnapshot get snapshot => _snapshot;

  /// The icon and the panel are shown at all.
  bool get visible => _snapshot.available;

  /// The SSID being joined from the panel; null when idle.
  String? get joining => _joining;
  String? _joining;

  /// "Проверить интернет" is running.
  bool get checking => _checking;
  bool _checking = false;

  /// The panel is looking for networks.
  bool get scanning => _scanning;
  bool _scanning = false;

  StreamSubscription<void>? _changes;
  Timer? _timer;
  Timer? _debounce;
  Timer? _uplinkTimer;
  NetworkSnapshot _nm = NetworkSnapshot.unavailable;
  int _panels = 0;
  bool _disposed = false;
  bool _started = false;

  /// Reads the state and starts following it.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    await refresh();
    try {
      _changes = backend.changes.listen((_) => _soon(), onError: (_) {});
    } catch (_) {
      // No change signals: the poll still runs.
    }
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    final every = _panels > 0 ? panelPoll : poll;
    // Zero: no polling (tests), the change signals only.
    if (_disposed || every <= Duration.zero) return;
    _timer = Timer.periodic(every, (_) => refresh());
  }

  void _soon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), refresh);
  }

  Future<void> refresh() async {
    final s = await backend.read();
    if (_disposed) return;
    _nm = s;
    _snapshot = _withUplink(s);
    _followUplink();
    notifyListeners();
  }

  /// [s] with the other link when NetworkManager has no connection.
  NetworkSnapshot _withUplink(NetworkSnapshot s) {
    final find = uplink;
    if (find == null || !s.available || s.online || s.connecting != null) {
      return s;
    }
    try {
      return s.withOtherLink(find());
    } catch (_) {
      return s;
    }
  }

  void _followUplink() {
    final want =
        uplink != null &&
        uplinkPoll > Duration.zero &&
        _nm.available &&
        !_nm.online;
    if (!want) {
      _uplinkTimer?.cancel();
      _uplinkTimer = null;
      return;
    }
    _uplinkTimer ??= Timer.periodic(uplinkPoll, (_) => checkUplink());
  }

  /// Re-reads the other link only (cheap: a few system files).
  @visibleForTesting
  void checkUplink() {
    if (_disposed) return;
    final s = _withUplink(_nm);
    if (s.otherLink == _snapshot.otherLink) return;
    _snapshot = s;
    notifyListeners();
  }

  /// The panel opened: re-read more often and look for networks.
  void panelOpened() {
    _panels++;
    _schedule();
    unawaited(scan());
  }

  void panelClosed() {
    if (_panels > 0) _panels--;
    _schedule();
  }

  Future<void> scan() async {
    if (_scanning) return;
    _scanning = true;
    _notify();
    try {
      await backend.scan();
      // Results come in over a few seconds.
      if (scanSettle > Duration.zero) {
        await Future<void>.delayed(scanSettle);
      }
      await refresh();
    } finally {
      _scanning = false;
      _notify();
    }
  }

  Future<ConnectResult> connect(WifiNetwork n, {String? password}) =>
      _join(n.ssid, () => backend.connect(n, password: password));

  Future<ConnectResult> connectHidden(
    String ssid, {
    required WifiSecurity security,
    String? password,
  }) => _join(
    ssid,
    () => backend.connectHidden(ssid, security: security, password: password),
  );

  Future<ConnectResult> _join(
    String ssid,
    Future<ConnectResult> Function() run,
  ) async {
    _joining = ssid;
    _notify();
    try {
      return await run();
    } finally {
      _joining = null;
      await refresh();
    }
  }

  Future<void> forget(String ssid) async {
    await backend.forget(ssid);
    await refresh();
  }

  Future<void> setAutoconnect(String ssid, bool on) async {
    await backend.setAutoconnect(ssid, on);
    await refresh();
  }

  Future<void> setWifiEnabled(bool on) async {
    try {
      await backend.setWifiEnabled(on);
    } catch (_) {
      // No permission: the switch stays as the system has it.
    }
    await refresh();
  }

  Future<NetConnectivity> checkInternet() async {
    _checking = true;
    _notify();
    try {
      final c = await backend.checkInternet();
      await refresh();
      // BUG-070: NetworkManager cannot see a link it does not manage.
      if (c == NetConnectivity.none && _snapshot.otherLink != null) {
        return NetConnectivity.unknown;
      }
      return c;
    } finally {
      _checking = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _debounce?.cancel();
    _uplinkTimer?.cancel();
    unawaited(_changes?.cancel());
    unawaited(backend.close());
    super.dispose();
  }
}
