// SPDX-License-Identifier: MPL-2.0
//
// The device's network for the job queue (NET-019): "Wi-Fi only"
// downloads wait on mobile data and every download waits offline. The
// platform reports the connection through connectivity_plus (BSD-3-Clause);
// on Linux a "none" is checked against the routing table (BUG-070).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../network/uplink_probe.dart';
import 'offline_downloads.dart';

/// The queue's network for a set of connections: Wi-Fi or Ethernet is
/// unmetered, mobile data alone is metered, nothing is offline. A VPN or
/// another kind counts as unmetered (desktops, emulators).
OfflineNetwork offlineNetworkOf(List<ConnectivityResult> results) {
  if (results.isEmpty || results.every((r) => r == ConnectivityResult.none)) {
    return OfflineNetwork.offline;
  }
  if (results.any(
    (r) =>
        r == ConnectivityResult.wifi ||
        r == ConnectivityResult.ethernet ||
        r == ConnectivityResult.vpn ||
        r == ConnectivityResult.other,
  )) {
    return OfflineNetwork.unmetered;
  }
  if (results.contains(ConnectivityResult.mobile)) {
    return OfflineNetwork.metered;
  }
  return OfflineNetwork.unmetered;
}

/// Reports the network to [offline] now and on every change. Without the
/// plugin (an unsupported desktop) the queue keeps its default, online.
void watchNetwork(OfflineController offline) {
  Future<void> report(List<ConnectivityResult> r) async {
    try {
      await offline.setNetwork(offlineNetworkOf(r));
    } catch (e) {
      debugPrint('Network not reported: $e');
    }
  }

  listenConnectivity(report, what: 'downloads');
}

/// Calls [report] with the platform's connections now and on every
/// change. QA-016: on Linux the plugin talks to NetworkManager over the
/// system D-Bus, and without one (containers, minimal desktops) its
/// signal stream throws outside the returned futures; the guarded zone
/// keeps those errors from surfacing as uncaught. BUG-070: on Linux a
/// "none" (or no answer) is checked against the routing table first.
/// BUG-480: elsewhere a "none" is asked again until it is over
/// ([OfflineRecheck]).
void listenConnectivity(
  void Function(List<ConnectivityResult>) report, {
  required String what,
  bool? linux,
}) {
  final confirm = (linux ?? (!kIsWeb && Platform.isLinux))
      ? ConnectivityConfirm(report, uplink: const UplinkProbe().find)
      : null;
  runZonedGuarded(
    () {
      final connectivity = Connectivity();
      final onResult =
          confirm?.plugin ??
          OfflineRecheck(report, ask: connectivity.checkConnectivity).plugin;
      unawaited(
        connectivity.checkConnectivity().then(
          onResult,
          // BUG-750: a phone counts as on mobile data until it is told what
          // it is on: no answer at all must not hold its downloads for good.
          onError: (_) => confirm == null
              ? report(const [ConnectivityResult.other])
              : confirm.pluginFailed(),
        ),
      );
      connectivity.onConnectivityChanged.listen(
        onResult,
        onError: (_) => confirm?.pluginFailed(),
      );
    },
    (e, _) {
      confirm?.pluginFailed();
      debugPrint('Network state unavailable for $what: $e');
    },
  );
  confirm?.start();
}

/// BUG-070: the Linux plugin only knows the links NetworkManager manages.
/// Next to systemd-networkd, ifupdown, Docker or a VPN it manages an
/// unused Wi-Fi adapter at most and says "none" while the cable works.
/// So whenever the plugin says "none" or does not answer, the routing
/// table decides: a default route through a link that is up is online.
/// While it decides, it is read again every [every], so a pulled cable
/// is offline within seconds and a plugged one online again.
class ConnectivityConfirm {
  ConnectivityConfirm(
    this._report, {
    required this.uplink,
    this.every = const Duration(seconds: 5),
  });

  final void Function(List<ConnectivityResult>) _report;

  /// Finds the link with the default route (the routing table).
  final Uplink? Function() uplink;
  final Duration every;

  /// The plugin's latest answer; null before it or after it failed.
  List<ConnectivityResult>? _plugin;
  List<ConnectivityResult>? _last;
  Timer? _timer;

  /// What was reported last; null before the first report.
  List<ConnectivityResult>? get last => _last;

  /// The routing table is being re-read.
  bool get polling => _timer != null;

  /// Reports a first answer from the routing table, before the plugin's.
  void start() => check();

  void plugin(List<ConnectivityResult> r) {
    _plugin = r;
    check();
  }

  void pluginFailed() {
    _plugin = null;
    check();
  }

  /// Decides and reports on a change.
  void check() {
    final plugin = _plugin;
    final List<ConnectivityResult> now;
    if (plugin != null && offlineNetworkOf(plugin) != OfflineNetwork.offline) {
      now = plugin;
      _timer?.cancel();
      _timer = null;
    } else {
      now = switch (uplink()) {
        null => const [ConnectivityResult.none],
        Uplink(kind: UplinkKind.ethernet) => const [
          ConnectivityResult.ethernet,
        ],
        Uplink(kind: UplinkKind.wireless) => const [ConnectivityResult.wifi],
        Uplink(kind: UplinkKind.other) => const [ConnectivityResult.other],
      };
      if (every > Duration.zero) {
        _timer ??= Timer.periodic(every, (_) => check());
      }
    }
    final last = _last;
    if (last != null && listEquals(last, now)) return;
    _last = now;
    _report(now);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// The default download folder: the app's external files on Android (no
/// permission, usually the larger volume), else `<data>/downloads/offline`.
Future<String> offlineFolder(String dataDir) async {
  if (Platform.isAndroid) {
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) return offlineFolderIn(external.path);
    } catch (e) {
      debugPrint('External storage unavailable: $e');
    }
  }
  return offlineFolderIn(dataDir);
}

/// `<base>/downloads/offline` joined with the separators of [context]
/// (BUG-022: `C:\…\Kinolune\downloads\offline` on Windows).
@visibleForTesting
String offlineFolderIn(String base, {p.Context? context}) =>
    (context ?? p.context).join(base, 'downloads', 'offline');

/// Asks again while the platform says "none": iOS does not always tell that
/// the network is back, and the app stayed offline until its next start.
class OfflineRecheck {
  OfflineRecheck(
    this.report, {
    required this.ask,
    this.every = const Duration(seconds: 15),
  });

  final void Function(List<ConnectivityResult>) report;
  final Future<List<ConnectivityResult>> Function() ask;
  final Duration every;
  Timer? _timer;

  static bool _none(List<ConnectivityResult> r) =>
      offlineNetworkOf(r) == OfflineNetwork.offline;

  /// What the platform says.
  void plugin(List<ConnectivityResult> r) {
    _timer?.cancel();
    _timer = _none(r) ? Timer(every, _again) : null;
    report(r);
  }

  Future<void> _again() async {
    final mine = _timer;
    List<ConnectivityResult> r;
    try {
      r = await ask();
    } catch (_) {
      r = const [];
    }
    // The platform spoke meanwhile.
    if (!identical(mine, _timer)) return;
    if (_none(r)) {
      _timer = Timer(every, _again);
    } else {
      plugin(r);
    }
  }
}
