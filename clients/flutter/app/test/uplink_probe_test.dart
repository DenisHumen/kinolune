// SPDX-License-Identifier: MPL-2.0
//
// BUG-070: on Linux "no network" from NetworkManager (connectivity_plus)
// is checked against the kernel's routing table. A fake routing table and
// a fake plugin: NetworkManager next to systemd-networkd says "none"
// while the cable works; a pulled cable is offline, a plugged one online.

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/network/uplink_probe.dart';
import 'package:kinolune/offline/network_watch.dart';
import 'package:kinolune/offline/offline_downloads.dart';

const _routeHeader =
    'Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n';

String _route4(List<String> lines) => _routeHeader + lines.join('\n');

const _default4 =
    'enp3s0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0';
const _subnet4 =
    'enp3s0\t0000A8C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\t0\t0\t0';

const _lo6Reject =
    '00000000000000000000000000000000 00 00000000000000000000000000000000 00 '
    '00000000000000000000000000000000 ffffffff 00000001 00000000 00200200       lo';
const _default6 =
    '00000000000000000000000000000000 00 00000000000000000000000000000000 00 '
    'fe800000000000000000000000000001 00000400 00000001 00000000 00000003     wg0';

/// A fake /proc and /sys.
class _Sys {
  final files = <String, String>{};
  final dirs = <String>{};

  UplinkProbe get probe => UplinkProbe(
    read: (p) => files[p],
    exists: (p) => files.containsKey(p) || dirs.contains(p),
  );

  void link(
    String name, {
    String state = 'up',
    String carrier = '1',
    bool wireless = false,
    bool physical = true,
  }) {
    files['/sys/class/net/$name/operstate'] = '$state\n';
    files['/sys/class/net/$name/carrier'] = '$carrier\n';
    files['/sys/class/net/$name/type'] = '1\n';
    if (wireless) dirs.add('/sys/class/net/$name/wireless');
    if (physical) dirs.add('/sys/class/net/$name/device');
  }
}

void main() {
  group('routing table', () {
    test('IPv4 default route, not the subnet route', () {
      expect(defaultRouteInterfaces4(_route4([_subnet4, _default4])), [
        'enp3s0',
      ]);
      expect(defaultRouteInterfaces4(_route4([_subnet4])), isEmpty);
      expect(defaultRouteInterfaces4(''), isEmpty);
    });

    test('IPv4: loopback, down and reject routes do not count', () {
      expect(
        defaultRouteInterfaces4(
          _route4([
            'lo\t00000000\t00000000\t0001\t0\t0\t0\t00000000\t0\t0\t0',
            'eth0\t00000000\t0100A8C0\t0002\t0\t0\t0\t00000000\t0\t0\t0',
            'eth1\t00000000\t00000000\t0201\t0\t0\t0\t00000000\t0\t0\t0',
          ]),
        ),
        isEmpty,
      );
    });

    test('IPv6 default route; the unreachable one on lo does not count', () {
      expect(defaultRouteInterfaces6('$_lo6Reject\n$_default6\n'), ['wg0']);
      expect(defaultRouteInterfaces6(_lo6Reject), isEmpty);
    });
  });

  group('probe', () {
    test('a cable managed by systemd-networkd is an ethernet uplink', () {
      final sys = _Sys()
        ..files['/proc/net/route'] = _route4([_default4, _subnet4])
        ..link('enp3s0');
      expect(sys.probe.find(), const Uplink('enp3s0', UplinkKind.ethernet));
    });

    test('a pulled cable is no uplink, even before the route goes', () {
      final sys = _Sys()
        ..files['/proc/net/route'] = _route4([_default4])
        ..link('enp3s0', state: 'down', carrier: '0');
      expect(sys.probe.find(), isNull);
      sys.link('enp3s0', state: 'up', carrier: '0');
      expect(sys.probe.find(), isNull, reason: 'no carrier');
    });

    test('Wi-Fi under iwd, a VPN-only machine, a bridge', () {
      final sys = _Sys()
        ..files['/proc/net/route'] = _route4([
          _default4.replaceFirst('enp3s0', 'wlan0'),
        ])
        ..link('wlan0', wireless: true);
      expect(sys.probe.find(), const Uplink('wlan0', UplinkKind.wireless));

      final vpn = _Sys()
        ..files['/proc/net/ipv6_route'] = '$_lo6Reject\n$_default6\n'
        // tun/WireGuard: operstate "unknown", no carrier file.
        ..files['/sys/class/net/wg0/operstate'] = 'unknown\n';
      expect(vpn.probe.find(), const Uplink('wg0', UplinkKind.other));

      final bridge = _Sys()
        ..files['/proc/net/route'] = _route4([
          _default4.replaceFirst('enp3s0', 'br0'),
        ])
        ..link('br0', physical: false);
      expect(bridge.probe.find(), const Uplink('br0', UplinkKind.other));
    });

    test('nothing readable (no /proc): no uplink', () {
      expect(_Sys().probe.find(), isNull);
    });
  });

  group('confirm', () {
    late Uplink? uplink;
    late List<List<ConnectivityResult>> reports;
    late ConnectivityConfirm c;

    setUp(() {
      uplink = null;
      reports = [];
      c = ConnectivityConfirm(
        reports.add,
        uplink: () => uplink,
        every: Duration.zero,
      );
    });

    test('NetworkManager says none, the cable works: online', () {
      uplink = const Uplink('enp3s0', UplinkKind.ethernet);
      c.start();
      c.plugin(const [ConnectivityResult.none]);
      expect(reports, [
        [ConnectivityResult.ethernet],
      ], reason: 'one report, no flicker to offline');
      expect(offlineNetworkOf(c.last!), OfflineNetwork.unmetered);
    });

    test('cable pulled: offline; plugged back: online', () {
      uplink = const Uplink('enp3s0', UplinkKind.ethernet);
      c.plugin(const [ConnectivityResult.none]);
      uplink = null;
      c.check();
      expect(c.last, [ConnectivityResult.none]);
      uplink = const Uplink('enp3s0', UplinkKind.ethernet);
      c.check();
      expect(reports, [
        [ConnectivityResult.ethernet],
        [ConnectivityResult.none],
        [ConnectivityResult.ethernet],
      ]);
    });

    test('the plugin is trusted when it sees a connection', () {
      uplink = null;
      c.plugin(const [ConnectivityResult.mobile]);
      expect(c.last, [ConnectivityResult.mobile]);
      expect(c.polling, isFalse);
    });

    test('real offline stays offline', () {
      c.start();
      c.plugin(const [ConnectivityResult.none]);
      expect(reports, [
        [ConnectivityResult.none],
      ]);
    });

    test('no plugin (no D-Bus): the routing table alone decides', () {
      uplink = const Uplink('wlan0', UplinkKind.wireless);
      c.pluginFailed();
      expect(c.last, [ConnectivityResult.wifi]);
    });

    test('re-reads the table on its own while the plugin says none', () {
      final timed = ConnectivityConfirm(
        reports.add,
        uplink: () => uplink,
        every: const Duration(seconds: 5),
      );
      addTearDown(timed.dispose);
      timed.plugin(const [ConnectivityResult.none]);
      expect(timed.polling, isTrue);
      timed.plugin(const [ConnectivityResult.wifi]);
      expect(timed.polling, isFalse);
    });
  });
}
