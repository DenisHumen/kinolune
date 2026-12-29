// SPDX-License-Identifier: MPL-2.0
//
// SRV-029 (ADR-0262): what this device remembers about its own servers at
// home, for the question «are we away, and would the server answer there?»
// (away_access.dart). Kept on this device only, over restarts:
// - the networks of this device from which a server answered at its home
//   address: a home behind two routers has more than one, and none of them
//   is «away»;
// - whether the server stopped answering while this device was at home: then
//   it is switched off, and nothing we offer would help.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../services/preferences.dart';
import 'availability.dart';
import 'away_access.dart';
import 'remote_access.dart';
import 'source_manager.dart';

class HomeMemory {
  HomeMemory(this._prefs);

  static const _key = 'own_server_home';

  /// A server is silent at home after this: the Wi-Fi of a home that is
  /// being left still looks connected for a moment.
  static const silentAfter = Duration(minutes: 2);

  /// More networks than a home has are not kept.
  static const _most = 8;

  final Preferences _prefs;
  Map<String, ({Set<String> networks, bool silent})>? _all;
  Future<void> _work = Future.value();
  AvailabilityService? _availability;
  final _status = <String, Availability>{};
  final _later = <String, Timer>{};

  Future<Map<String, ({Set<String> networks, bool silent})>> _load() async {
    if (_all case final all?) return all;
    final read = <String, ({Set<String> networks, bool silent})>{};
    try {
      final raw = await _prefs.read(_key);
      if (raw != null) {
        for (final MapEntry(:key, :value)
            in (jsonDecode(raw) as Map<String, dynamic>).entries) {
          value as Map<String, dynamic>;
          read[key] = (
            networks: {...(value['networks'] as List).cast<String>()},
            silent: value['silent'] == true,
          );
        }
      }
    } catch (e) {
      debugPrint('Memory of the home network not read: $e');
    }
    return _all ??= read;
  }

  /// The networks source [id] answered from at its home address.
  Future<Set<String>> networks(String id) async =>
      (await _load())[id]?.networks ?? const {};

  /// Source [id] stopped answering while this device was at home, and has
  /// not answered since.
  Future<bool> silentAtHome(String id) async =>
      (await _load())[id]?.silent ?? false;

  /// The server of [id] answered; at its home address when [lan].
  Future<void> answered(
    String id,
    DeviceNetwork network, {
    required bool lan,
  }) => _change(id, (now) {
    final here = lan ? homeNetworks(network) : const <String>{};
    final all = {...now.networks, ...here}.toList();
    return (
      networks: all.length > _most
          ? all.sublist(all.length - _most).toSet()
          : all.toSet(),
      silent: false,
    );
  });

  /// The server of [id] does not answer. Counts only at home.
  Future<void> silent(String id, DeviceNetwork network) => _change(
    id,
    (now) => (
      networks: now.networks,
      silent:
          now.silent ||
          homeNetworks(network).any((n) => now.networks.contains(n)),
    ),
  );

  Future<void> _change(
    String id,
    ({Set<String> networks, bool silent}) Function(
      ({Set<String> networks, bool silent}) now,
    )
    f,
  ) => _work = _work.then((_) async {
    final all = await _load();
    final now = all[id] ?? (networks: const <String>{}, silent: false);
    final next = f(now);
    if (setEquals(next.networks, now.networks) && next.silent == now.silent) {
      return;
    }
    all[id] = next;
    try {
      await _prefs.write(
        _key,
        jsonEncode({
          for (final MapEntry(:key, :value) in all.entries)
            key: {'networks': value.networks.toList(), 'silent': value.silent},
        }),
      );
    } catch (e) {
      debugPrint('Memory of the home network not kept: $e');
    }
  });

  /// Follows the own servers of [sources] while the app runs.
  void watch(
    AvailabilityService availability,
    RemoteAccessLink link,
    List<ManagedSource> Function() sources,
  ) {
    if (_availability != null) return;
    _availability = availability;
    void look() {
      for (final m in sources()) {
        if (m.type != SourceType.kinolune) continue;
        final status = availability.ofSource(m.id)?.status;
        if (status == null || _status[m.id] == status) continue;
        _status[m.id] = status;
        _later.remove(m.id)?.cancel();
        if (status.isUp) {
          unawaited(_answered(link, m.id));
        } else if (status == Availability.unavailable) {
          _later[m.id] = Timer(silentAfter, () async {
            if (_status[m.id] == Availability.unavailable) {
              await silent(m.id, await deviceNetwork());
            }
          });
        }
      }
    }

    availability.addListener(look);
    look();
  }

  Future<void> _answered(RemoteAccessLink link, String id) async {
    try {
      final route = (await link.state(id)).route;
      await answered(id, await deviceNetwork(), lan: route == RemoteRoute.lan);
    } catch (e) {
      debugPrint('Way to $id not read: $e');
    }
  }
}

/// The networks this device is in now, as `192.168.1`: private IPv4 ones on
/// Wi-Fi or a cable, none behind a VPN. The system does not say how wide a
/// network is, so a wider one is several of these, each remembered.
Set<String> homeNetworks(DeviceNetwork network) {
  final links = network.links;
  if (links.contains(ConnectivityResult.vpn) ||
      !(links.contains(ConnectivityResult.wifi) ||
          links.contains(ConnectivityResult.ethernet))) {
    return const {};
  }
  return {
    for (final a in network.own)
      if (isPrivateAddress(a)) networkOf(a),
  };
}

/// `192.168.1` of 192.168.1.7.
String networkOf(InternetAddress a) => a.rawAddress.take(3).join('.');

/// A home network: 10/8, 172.16/12, 192.168/16.
bool isPrivateAddress(InternetAddress a) {
  if (a.type != InternetAddressType.IPv4) return false;
  final b = a.rawAddress;
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
      (b[0] == 192 && b[1] == 168);
}
