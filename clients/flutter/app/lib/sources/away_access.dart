// SPDX-License-Identifier: MPL-2.0
//
// SRV-029 (ADR-0262): the person is not at home and wants something from
// the own server. What the app says then is decided here, without a
// widget: whether this device surely is in another network, and what is
// true for this person in this build. In doubt it is an ordinary «does not
// answer», never an offer. The window is screens/away_offer.dart.

import 'dart:io' show InternetAddress, InternetAddressType, NetworkInterface;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'remote_access.dart';

/// The connections of this device and its own addresses.
typedef DeviceNetwork = ({
  List<ConnectivityResult> links,
  List<InternetAddress> own,
});

/// Reads [DeviceNetwork]; tests replace it.
@visibleForTesting
Future<DeviceNetwork> Function() readDeviceNetwork = _readDeviceNetwork;

/// What this device is connected to now; nothing when it cannot be told.
Future<DeviceNetwork> deviceNetwork() => readDeviceNetwork();

Future<DeviceNetwork> _readDeviceNetwork() async {
  try {
    final links = await Connectivity().checkConnectivity();
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    return (links: links, own: [for (final i in interfaces) ...i.addresses]);
  } catch (e) {
    debugPrint('Network of the device not read: $e');
    return (
      links: const <ConnectivityResult>[],
      own: const <InternetAddress>[],
    );
  }
}

/// Whether this device surely is not in the home network of the server at
/// [address] (its address at home). Mobile data alone is; on Wi-Fi only when
/// none of the device's own addresses is of the server's network and no
/// device of the family is seen ([familySeen]). A VPN, a name instead of an
/// address or no answer: not sure, so false.
bool surelyAway({
  required DeviceNetwork network,
  required String address,
  required bool familySeen,
}) {
  final links = network.links.toSet()..remove(ConnectivityResult.none);
  if (links.isEmpty || links.contains(ConnectivityResult.vpn)) return false;
  final lan =
      links.contains(ConnectivityResult.wifi) ||
      links.contains(ConnectivityResult.ethernet);
  if (links.contains(ConnectivityResult.mobile) && !lan) return true;
  if (!lan || familySeen) return false;
  final server = InternetAddress.tryParse(Uri.tryParse(address)?.host ?? '');
  if (server == null || !_private(server)) return false;
  final own = [
    for (final a in network.own)
      if (a.type == InternetAddressType.IPv4 && !a.isLoopback) a,
  ];
  return own.isNotEmpty && !own.any((a) => _sameNetwork(a, server));
}

/// A home network: 10/8, 172.16/12, 192.168/16.
bool _private(InternetAddress a) {
  if (a.type != InternetAddressType.IPv4) return false;
  final b = a.rawAddress;
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
      (b[0] == 192 && b[1] == 168);
}

/// The mask of the interface is not known here; homes have /24.
bool _sameNetwork(InternetAddress a, InternetAddress b) {
  final x = a.rawAddress, y = b.rawAddress;
  return x[0] == y[0] && x[1] == y[1] && x[2] == y[2];
}

/// What the app says when the own server cannot be reached from here.
enum AwayOffer {
  /// Nothing of its own: the ordinary «does not answer».
  none,

  /// Has Kinolune+; the server hears of it at home.
  openAtHome,

  /// Has Kinolune+; we run no relay yet.
  relayNotReady,

  /// Has Kinolune+; its traffic of the month is used up (BUG-349).
  usedUp,

  /// No Kinolune+, and we run no relay yet: «Скоро», nothing to press.
  soon,

  /// No Kinolune+, nothing is sold yet: a gift code works.
  gift,

  /// No Kinolune+, this build may sell it.
  buy,

  /// A build of a store that sells nothing: no word about paying.
  neutral,
}

/// What is true now. [supervised]: a kid's or a restricted profile.
/// [backend]: this build has accounts. [subscribed]: `Entitlements` gives
/// our relay. [relayRuns]: we run it. [store]: the build may not lead to a
/// payment outside the store; [selling]: Kinolune+ can be bought here and
/// now.
AwayOffer awayOffer({
  required RemoteAccessState state,
  required bool supervised,
  required bool backend,
  required bool subscribed,
  required bool relayRuns,
  required bool store,
  required bool selling,
}) {
  // A way of their own was chosen, or access is off: not our business.
  if (supervised ||
      !backend ||
      !state.enabled ||
      state.route != null ||
      state.relay != RemoteRelay.plus) {
    return AwayOffer.none;
  }
  switch (state.problem) {
    case RemoteProblem.off ||
        RemoteProblem.serverOff ||
        RemoteProblem.noPath ||
        RemoteProblem.noServerRelay ||
        RemoteProblem.noTunnel:
      return AwayOffer.none;
    case RemoteProblem.relayLimitReached || RemoteProblem.relayFull:
      return AwayOffer.usedUp;
    case RemoteProblem.waiting ||
        RemoteProblem.notLearned ||
        RemoteProblem.plusInactive ||
        RemoteProblem.unreachable ||
        null:
      break;
  }
  if (subscribed) {
    if (!relayRuns) return AwayOffer.relayNotReady;
    return switch (state.problem) {
      RemoteProblem.waiting || RemoteProblem.notLearned => AwayOffer.openAtHome,
      // Everything is in place, the server itself is silent.
      _ => AwayOffer.none,
    };
  }
  if (store && !selling) return AwayOffer.neutral;
  if (!relayRuns) return AwayOffer.soon;
  return selling ? AwayOffer.buy : AwayOffer.gift;
}
