// SPDX-License-Identifier: MPL-2.0
//
// Which performance profile a device gets (DSN-012: «на Fire TV Stick blur
// выключается автоматически»). The platform layer reports a few facts; the
// rule lives here so it is tested in one place and every client applies
// the same one. A reduced profile turns PaGlass opaque and PaAmbientLight
// still.

import 'package:flutter/foundation.dart';

import 'glass.dart';

/// What the platform knows about the device, as far as the material is
/// concerned. Unknown facts stay at their defaults.
@immutable
class PaDeviceFacts {
  /// Facts of one device.
  const PaDeviceFacts({
    this.manufacturer = '',
    this.model = '',
    this.television = false,
    this.lowRam = false,
    this.memoryMb = 0,
    this.powerSave = false,
  });

  /// From the map the Android side sends (`performanceFacts`).
  factory PaDeviceFacts.fromMap(Map<Object?, Object?> m) => PaDeviceFacts(
        manufacturer: (m['manufacturer'] as String?) ?? '',
        model: (m['model'] as String?) ?? '',
        television: (m['tv'] as bool?) ?? false,
        lowRam: (m['lowRam'] as bool?) ?? false,
        memoryMb: (m['memoryMb'] as num?)?.toInt() ?? 0,
        powerSave: (m['powerSave'] as bool?) ?? false,
      );

  /// `Build.MANUFACTURER` on Android («Amazon»).
  final String manufacturer;

  /// `Build.MODEL` on Android (Fire TV: «AFT…»).
  final String model;

  /// A TV (leanback or TV UI mode).
  final bool television;

  /// `ActivityManager.isLowRamDevice`.
  final bool lowRam;

  /// Total RAM in MiB; 0 — unknown.
  final int memoryMb;

  /// Battery saver is on.
  final bool powerSave;

  /// TVs with less memory than this get the reduced profile.
  static const int tvMemoryMb = 3072;

  /// An Amazon Fire TV (stick, cube or a TV with Fire OS).
  bool get fireTv =>
      manufacturer.toLowerCase() == 'amazon' &&
      (television || model.toUpperCase().startsWith('AFT'));

  /// The profile: reduced on Fire TV, on other TV boxes with less than
  /// [tvMemoryMb] of RAM, on low-RAM devices and in battery saver; full
  /// otherwise.
  PaPerformanceProfile get profile {
    if (powerSave || lowRam || fireTv) return PaPerformanceProfile.reduced;
    if (television && memoryMb > 0 && memoryMb < tvMemoryMb) {
      return PaPerformanceProfile.reduced;
    }
    return PaPerformanceProfile.full;
  }

  @override
  bool operator ==(Object other) =>
      other is PaDeviceFacts &&
      other.manufacturer == manufacturer &&
      other.model == model &&
      other.television == television &&
      other.lowRam == lowRam &&
      other.memoryMb == memoryMb &&
      other.powerSave == powerSave;

  @override
  int get hashCode =>
      Object.hash(manufacturer, model, television, lowRam, memoryMb, powerSave);
}
