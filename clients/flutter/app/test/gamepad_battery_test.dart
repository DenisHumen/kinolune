// SPDX-License-Identifier: MPL-2.0
//
// DSN-074: what Windows and Linux say of the battery of a gamepad.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/tv_mode/gamepad_battery.dart';

void main() {
  test('XInput: only a battery that is low or empty', () {
    const wired = 1, alkaline = 2, nimh = 3, unknown = 255, gone = 0;
    const empty = 0, low = 1, medium = 2, full = 3;
    for (final type in [alkaline, nimh]) {
      expect(xinputRunsOut(type, empty), isTrue);
      expect(xinputRunsOut(type, low), isTrue);
      expect(xinputRunsOut(type, medium), isFalse);
      expect(xinputRunsOut(type, full), isFalse);
    }
    for (final type in [wired, unknown, gone]) {
      expect(xinputRunsOut(type, empty), isFalse, reason: '$type');
    }
  });

  test('the system of this computer answers', () async {
    expect(await systemPadRunsOut(), isA<bool>());
  });

  group('Linux', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('pads'));
    tearDown(() => root.deleteSync(recursive: true));

    void supply(String name, Map<String, String> says) {
      final of = Directory('${root.path}/$name')..createSync();
      says.forEach((k, v) => File('${of.path}/$k').writeAsStringSync('$v\n'));
    }

    test('a gamepad by its percent or its level', () async {
      expect(await linuxPadRunsOut(root), isFalse);
      supply('ps-controller-battery-a', {
        'status': 'Discharging',
        'capacity': '40',
      });
      supply('xpadneo_batt_0', {
        'status': 'Discharging',
        'capacity_level': 'Normal',
      });
      expect(await linuxPadRunsOut(root), isFalse);
      supply('xpadneo_batt_0', {'capacity_level': 'Low'});
      expect(await linuxPadRunsOut(root), isTrue);
      supply('xpadneo_batt_0', {'status': 'Charging'});
      expect(await linuxPadRunsOut(root), isFalse);
      supply('ps-controller-battery-a', {'capacity': '10'});
      expect(await linuxPadRunsOut(root), isTrue);
    });

    test('a laptop, a mouse and no folder at all say nothing', () async {
      supply('BAT0', {'status': 'Discharging', 'capacity': '3'});
      supply('hidpp_battery_0', {'status': 'Discharging', 'capacity': '3'});
      expect(await linuxPadRunsOut(root), isFalse);
      expect(await linuxPadRunsOut(Directory('${root.path}/nothing')), isFalse);
    });
  });
}
