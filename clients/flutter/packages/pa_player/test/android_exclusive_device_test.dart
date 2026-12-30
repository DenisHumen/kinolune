// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/android_exclusive_device.dart';
import 'package:pa_player/src/engine/exclusive_device.dart';
import 'package:pa_player/src/engine/exclusive_output.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(AndroidExclusiveDevice.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? Function(MethodCall call)? system;

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return system?.call(call);
    });
  });
  tearDown(() {
    system = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  AudioShape shape({
    int rate = 44100,
    String channels = 'stereo',
    String format = 's16',
  }) => AudioShape(sampleRate: rate, channels: channels, format: format);

  test('the DAC is asked for the format of the file', () async {
    system = (call) => call.method == 'take' ? 's24' : null;
    final device = AndroidExclusiveDevice();
    expect(device.perFormat, isTrue);
    expect(
      await device.take(
        onLost: () {},
        shape: shape(rate: 96000, format: 's32p'),
      ),
      {'aaudio-pcm-format': 's24', 'audio-device': 'aaudio'},
    );
    expect(calls.single.arguments, {'rate': 96000, 'bits': 32});
    // Every property that is set has a value to go back to.
    expect(device.shared.keys, {'aaudio-pcm-format', 'audio-device'});
    await device.give();
    expect(calls.last.method, 'give');
  });

  test('MP3, mono and surround are not asked for', () async {
    system = (call) => 's16';
    final device = AndroidExclusiveDevice();
    for (final s in [
      shape(format: 'floatp'),
      shape(channels: 'mono'),
      shape(channels: '5.1'),
      null,
    ]) {
      expect(await device.take(onLost: () {}, shape: s), isNull);
    }
    expect(calls.map((c) => c.method).toSet(), {'give'});
  });

  test('no such format, or an error: the shared output', () async {
    final device = AndroidExclusiveDevice();
    expect(await device.take(onLost: () {}, shape: shape()), isNull);
    system = (_) => throw PlatformException(code: 'x');
    expect(await device.take(onLost: () {}, shape: shape()), isNull);
    await device.give();
  });

  test('an unplugged DAC is told', () async {
    system = (_) => 's16';
    var lost = 0;
    await AndroidExclusiveDevice().take(onLost: () => lost++, shape: shape());
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('lost')),
      (_) {},
    );
    expect(lost, 1);
  });

  test('offered only where the system says so', () async {
    system = (_) => true;
    expect(await AndroidExclusiveDevice.probe(), isTrue);
    expect(AndroidExclusiveDevice.available, isTrue);
    messenger.setMockMethodCallHandler(channel, null);
    expect(await AndroidExclusiveDevice.probe(), isFalse);
    expect(AndroidExclusiveDevice.available, isFalse);
  });

  test('24 packed bits do not keep 32', () {
    expect(ExclusiveOutput.exactBits('s32', packed: true), 24);
  });
}
