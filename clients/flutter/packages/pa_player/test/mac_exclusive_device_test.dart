// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/mac_exclusive_device.dart';

MacExclusiveDevice _device(MacOutput? output, {bool Function()? there}) =>
    MacExclusiveDevice(
      findOutput: () => output,
      connected: (uid) => there?.call() ?? true,
      every: const Duration(milliseconds: 5),
    );

void main() {
  const dac = MacOutput(uid: 'DAC:1', transport: 'usb ');

  test('the device is named outright, then the system chooses again', () async {
    final d = _device(dac);
    expect(await d.take(onLost: () {}), {
      'audio-device': 'coreaudio/DAC:1',
      'audio-exclusive': 'yes',
    });
    await d.give();
    expect(d.shared, {'audio-exclusive': 'no', 'audio-device': 'auto'});
  });

  test('not over the air, not mixed from several, not of another', () async {
    for (final transport in ['blue', 'blea', 'airp', 'grup', 'fgrp']) {
      final d = _device(MacOutput(uid: 'x', transport: transport));
      expect(await d.take(onLost: () {}), isNull, reason: transport);
    }
    const busy = MacOutput(uid: 'x', transport: 'usb ', heldByAnother: true);
    expect(await _device(busy).take(onLost: () {}), isNull);
    expect(await _device(null).take(onLost: () {}), isNull);
  });

  test('unplugged: told once, and not after it was given back', () async {
    var there = true, lost = 0;
    final d = _device(dac, there: () => there);
    await d.take(onLost: () => lost++);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(lost, 0);
    there = false;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(lost, 1);

    there = true;
    await d.take(onLost: () => lost++);
    await d.give();
    there = false;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(lost, 1);
  });

  test('codes of CoreAudio', () {
    expect(CoreAudio.code('usb '), 0x75736220);
    expect(CoreAudio.fourChars(0x75736220), 'usb ');
  });

  test('this Mac names its output', () {
    final output = CoreAudio.defaultOutput();
    if (output == null) return; // a machine without sound
    expect(output.uid, isNotEmpty);
    expect(output.transport, hasLength(4));
    expect(CoreAudio.connected(output.uid), isTrue);
    expect(CoreAudio.connected('no such device'), isFalse);
  }, skip: Platform.isMacOS ? false : 'CoreAudio');
}
