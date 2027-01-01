// SPDX-License-Identifier: MPL-2.0
//
// Whether a gamepad runs out of power (DSN-074, docs/design/tv-mode.md
// 10.13): it is said once, while there is still time to plug it in. Windows
// tells it of every gamepad it knows as an Xbox one, Linux of those whose
// driver reports a battery. Nobody is asked on other systems.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// `XINPUT_BATTERY_INFORMATION`.
final class _Battery extends Struct {
  @Uint8()
  external int type;
  @Uint8()
  external int level;
}

typedef _AskC = Uint32 Function(Uint32, Uint8, Pointer<_Battery>);
typedef _Ask = int Function(int, int, Pointer<_Battery>);

/// `XUSER_MAX_COUNT`, `BATTERY_DEVTYPE_GAMEPAD`.
const _places = 4, _gamepad = 0;

/// `BATTERY_TYPE_ALKALINE` and `_NIMH`: a wired one has no battery to run
/// out, and of an unknown type Windows does not know the level either.
const _batteries = {2, 3};

/// `BATTERY_LEVEL_LOW`; below it is an empty one.
const _low = 1;

/// Whether a battery of this type and level of XInput runs out.
@visibleForTesting
bool xinputRunsOut(int type, int level) =>
    _batteries.contains(type) && level <= _low;

bool _windows() {
  final battery = calloc<_Battery>();
  try {
    final ask = DynamicLibrary.open('xinput1_4.dll')
        .lookupFunction<_AskC, _Ask>('XInputGetBatteryInformation');
    for (var place = 0; place < _places; place++) {
      // Not 0: no gamepad in this place.
      if (ask(place, _gamepad, battery) != 0) continue;
      if (xinputRunsOut(battery.ref.type, battery.ref.level)) return true;
    }
    return false;
  } on ArgumentError catch (e) {
    debugPrint('Gamepad battery: $e');
    return false;
  } finally {
    calloc.free(battery);
  }
}

/// The batteries of gamepads among those of Linux: of Xbox, of PlayStation
/// and of Nintendo, by the names their drivers give.
final _padNames = RegExp(
  r'^(xpadneo|gip|xbox|ps-controller|sony_controller|nintendo_switch)',
  caseSensitive: false,
);

/// At this charge and below, percent.
const _lowPercent = 15;

/// Reads `/sys/class/power_supply` ([root]).
@visibleForTesting
Future<bool> linuxPadRunsOut(Directory root) async {
  Future<String?> read(Directory of, String name) async {
    try {
      return (await File('${of.path}/$name').readAsString()).trim();
    } on FileSystemException {
      return null;
    }
  }

  try {
    await for (final supply in root.list()) {
      final name = supply.path.split(Platform.pathSeparator).last;
      if (!_padNames.hasMatch(name.split('/').last)) continue;
      final of = Directory(supply.path);
      if (const {'Charging', 'Full'}.contains(await read(of, 'status'))) {
        continue;
      }
      final percent = int.tryParse(await read(of, 'capacity') ?? '');
      if (percent != null) {
        if (percent <= _lowPercent) return true;
        continue;
      }
      final level = await read(of, 'capacity_level');
      if (level == 'Low' || level == 'Critical') return true;
    }
  } on FileSystemException {
    // No such folder: a computer without batteries.
  }
  return false;
}

/// Whether some gamepad runs out of power now.
Future<bool> systemPadRunsOut() async {
  if (kIsWeb) return false;
  if (Platform.isWindows) return _windows();
  if (Platform.isLinux) {
    return linuxPadRunsOut(Directory('/sys/class/power_supply'));
  }
  return false;
}
