// SPDX-License-Identifier: MPL-2.0
//
// BUG-070: a local "is there any network" check for Linux that does not
// ask NetworkManager. NetworkManager often runs next to another manager
// (systemd-networkd, ifupdown, netplan on servers and NAS boxes, Docker,
// a VPN): it then manages only an unused Wi-Fi adapter and says
// "disconnected" while the cable works. The kernel's routing table knows
// better: a default route through an interface that is up means a way
// out. Reads two /proc files and a few /sys files; sends nothing.

import 'dart:io';

/// What kind of link carries the default route.
enum UplinkKind { ethernet, wireless, other }

/// The interface that carries the default route.
class Uplink {
  const Uplink(this.name, this.kind);

  final String name;
  final UplinkKind kind;

  @override
  bool operator ==(Object other) =>
      other is Uplink && other.name == name && other.kind == kind;

  @override
  int get hashCode => Object.hash(name, kind);

  @override
  String toString() => 'Uplink($name, ${kind.name})';
}

/// Reads a small system file; null when it is missing or unreadable.
typedef SysRead = String? Function(String path);

/// Whether a system file or directory exists.
typedef SysExists = bool Function(String path);

bool _sysExists(String path) {
  try {
    return FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
  } catch (_) {
    return false;
  }
}

String? _sysRead(String path) {
  try {
    return File(path).readAsStringSync();
  } catch (_) {
    return null;
  }
}

/// Finds the uplink from the routing table (`/proc/net/route` and
/// `/proc/net/ipv6_route`) and the links' state in `/sys/class/net`.
class UplinkProbe {
  const UplinkProbe({this.read = _sysRead, this.exists = _sysExists});

  final SysRead read;
  final SysExists exists;

  /// The interface that carries a default route and is not down; null
  /// when there is none (cable out, Wi-Fi off, no network at all).
  Uplink? find() {
    final names = <String>[
      ...defaultRouteInterfaces4(read('/proc/net/route') ?? ''),
      ...defaultRouteInterfaces6(read('/proc/net/ipv6_route') ?? ''),
    ];
    for (final name in names) {
      if (!_up(name)) continue;
      return Uplink(name, _kind(name));
    }
    return null;
  }

  /// Down only when the kernel says so: `operstate` is "unknown" for
  /// tun/WireGuard links that are up, and a link without carrier is out.
  bool _up(String name) {
    final state = read('/sys/class/net/$name/operstate')?.trim();
    if (state == 'down' || state == 'lowerlayerdown' || state == 'notpresent') {
      return false;
    }
    final carrier = read('/sys/class/net/$name/carrier')?.trim();
    return carrier != '0';
  }

  UplinkKind _kind(String name) {
    if (exists('/sys/class/net/$name/wireless') ||
        exists('/sys/class/net/$name/phy80211')) {
      return UplinkKind.wireless;
    }
    final type = read('/sys/class/net/$name/type')?.trim();
    final physical = exists('/sys/class/net/$name/device');
    // ARPHRD_ETHER on real hardware; bridges, VPNs, veths are "other".
    if (type == '1' && physical) return UplinkKind.ethernet;
    return UplinkKind.other;
  }
}

const _rtfUp = 0x1;
const _rtfReject = 0x200;

/// Interfaces with an IPv4 default route (destination and mask 0, up),
/// in table order; never loopback.
List<String> defaultRouteInterfaces4(String table) {
  final out = <String>[];
  for (final line in table.split('\n').skip(1)) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 8) continue;
    final name = f[0];
    final flags = int.tryParse(f[3], radix: 16) ?? 0;
    if (name == 'lo' || f[1] != '00000000' || f[7] != '00000000') continue;
    if (flags & _rtfUp == 0 || flags & _rtfReject != 0) continue;
    if (!out.contains(name)) out.add(name);
  }
  return out;
}

/// Interfaces with an IPv6 default route (`::/0`, up, not "unreachable"),
/// in table order; never loopback.
List<String> defaultRouteInterfaces6(String table) {
  final out = <String>[];
  for (final line in table.split('\n')) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 10) continue;
    final name = f[9];
    final flags = int.tryParse(f[8], radix: 16) ?? 0;
    if (name == 'lo' || f[0] != '0' * 32 || f[1] != '00') continue;
    if (flags & _rtfUp == 0 || flags & _rtfReject != 0) continue;
    if (!out.contains(name)) out.add(name);
  }
  return out;
}
