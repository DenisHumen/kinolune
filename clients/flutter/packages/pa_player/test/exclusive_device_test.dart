// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/exclusive_device.dart';

const _name = 'org.freedesktop.ReserveDevice1.Audio1';
final _path = DBusObjectPath('/org/freedesktop/ReserveDevice1/Audio1');

/// WirePlumber, as far as the protocol goes.
class _SoundServer extends DBusObject {
  _SoundServer(this.bus, {this.agrees = true}) : super(_path);

  final DBusClient bus;
  final bool agrees;
  int? asked;

  Future<void> start() async {
    await bus.registerObject(this);
    await bus.requestName(_name, flags: {DBusRequestNameFlag.allowReplacement});
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    asked = methodCall.values.single.asInt32();
    return DBusMethodSuccessResponse([DBusBoolean(agrees)]);
  }
}

void main() {
  // D-Bus over a Unix socket and the paths of /proc.
  final noLinux = Platform.isWindows ? 'not on Windows' : null;

  String pipeWire(Map<String, Object?> props, {String sink = 'usb'}) =>
      jsonEncode([
        {
          'type': 'PipeWire:Interface:Metadata',
          'metadata': [
            {
              'key': 'default.audio.sink',
              'value': {'name': sink},
            },
          ],
        },
        {
          'info': {
            'props': {
              'node.name': 'usb',
              'media.class': 'Audio/Sink',
              ...props,
            },
          },
        },
        {'info': null},
      ]);

  group('the device behind the default output', () {
    test('PipeWire: by its ALSA name', () {
      AlsaOutput? of(String path) => AlsaOutput.fromPipeWire(
        pipeWire({'alsa.card': 1, 'api.alsa.path': path}),
      );
      // Behind «front» there may be a software volume.
      expect(of('front:1'), const AlsaOutput(card: 1, pcm: 'hw:1,0'));
      expect(of('iec958:1'), const AlsaOutput(card: 1, pcm: 'iec958:1'));
      expect(of('hdmi:1,2'), const AlsaOutput(card: 1, pcm: 'hdmi:1,2'));
      // A use case profile: the prefix means nothing outside its process.
      expect(
        of('_ucm0001.hw:Generic,3'),
        const AlsaOutput(card: 1, pcm: 'hw:Generic,3'),
      );
    });

    test('PipeWire: by the numbers when the name may resample', () {
      expect(
        AlsaOutput.fromPipeWire(
          pipeWire({
            'alsa.card': 1,
            'alsa.device': '2',
            'api.alsa.path': 'sysdefault:1',
          }),
        ),
        const AlsaOutput(card: 1, pcm: 'hw:1,2'),
      );
    });

    test('Bluetooth, another sink or none: nothing to own', () {
      expect(AlsaOutput.fromPipeWire(pipeWire({})), isNull);
      expect(
        AlsaOutput.fromPipeWire(pipeWire({'alsa.card': 1}, sink: 'other')),
        isNull,
      );
      expect(AlsaOutput.fromPipeWire('[]'), isNull);
    });

    test('PulseAudio', () {
      final sinks = jsonEncode([
        {'name': 'a', 'properties': <String, Object?>{}},
        {
          'name': 'b',
          'properties': {'alsa.card': '2', 'alsa.device': '0'},
        },
      ]);
      expect(
        AlsaOutput.fromPulse(sinks, 'b'),
        const AlsaOutput(card: 2, pcm: 'hw:2,0'),
      );
      expect(AlsaOutput.fromPulse(sinks, 'a'), isNull);
      expect(AlsaOutput.fromPulse(sinks, 'c'), isNull);
    });
  });

  test('a card another program plays to is left alone', () {
    final proc = Directory.systemTemp.createTempSync('proc');
    addTearDown(() => proc.deleteSync(recursive: true));
    void write(String path, String text) => File('${proc.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    bool held() => LinuxExclusiveDevice.heldByAnother(1, proc: proc.path);
    const status = 'asound/card1/pcm0p/sub0/status';

    expect(held(), isFalse, reason: 'no such card');
    write(status, 'closed\n');
    expect(held(), isFalse);
    // A thread of the sound server, then of another program.
    write(status, 'state: RUNNING\nowner_pid   : 12\ntrigger_time: 1\n');
    write('12/status', 'Name:\tdata-loop.0\nTgid:\t10\n');
    write('10/comm', 'pipewire\n');
    expect(held(), isFalse);
    write('10/comm', 'aplay\n');
    expect(held(), isTrue);
    // It records only.
    write(status, 'closed\n');
    write('asound/card1/pcm0c/sub0/status', 'owner_pid   : 12\n');
    expect(held(), isFalse);
  }, skip: noLinux);

  group('the reservation', () {
    late DBusServer server;
    late DBusAddress address;
    late DBusClient other;

    setUp(() async {
      server = DBusServer();
      address = await server.listenAddress(
        DBusAddress.unix(dir: Directory.systemTemp),
      );
      other = DBusClient(address);
    });
    tearDown(() async {
      await other.close();
      await server.close();
    });

    LinuxExclusiveDevice device({AlsaOutput? output, bool busy = false}) =>
        LinuxExclusiveDevice(
          findOutput: () async => output,
          busy: (_) => busy,
          shortest: const Duration(milliseconds: 100),
          bus: () => DBusClient(address),
        );
    const usb = AlsaOutput(card: 1, pcm: 'hw:1,0');

    test('the sound server lets go, and gets the device back', () async {
      final sound = _SoundServer(other);
      await sound.start();
      final d = device(output: usb);
      expect(await d.take(onLost: () {}), {'audio-device': 'alsa/hw:1,0'});
      expect(sound.asked, DeviceReservation.priority);
      final owner = await other.getNameOwner(_name);
      expect(owner, isNot(other.uniqueName));
      expect(owner, isNotNull);
      final held = Stopwatch()..start();
      await d.give();
      // Not at once: the sound server is still putting the card away.
      expect(held.elapsedMilliseconds, greaterThan(50));
      expect(await other.getNameOwner(_name), isNot(owner));
      expect(d.shared, {'audio-device': 'auto'});
    });

    test('nobody reserves devices here', () async {
      final d = device(output: usb);
      expect(await d.take(onLost: () {}), isNotNull);
      await d.give();
    });

    test('its owner says no', () async {
      await _SoundServer(other, agrees: false).start();
      final d = device(output: usb);
      expect(await d.take(onLost: () {}), isNull);
      expect(await other.getNameOwner(_name), other.uniqueName);
    });

    test('another program holds the card: nobody is asked', () async {
      final sound = _SoundServer(other);
      await sound.start();
      expect(await device(output: usb, busy: true).take(onLost: () {}), isNull);
      expect(sound.asked, isNull);
    });

    test('no device to own', () async {
      expect(await device().take(onLost: () {}), isNull);
    });

    test('a more important program takes it over', () async {
      var lost = 0;
      final d = device(output: usb);
      await d.take(onLost: () => lost++);
      Future<bool> ask(int priority) async => (await other.callMethod(
        destination: _name,
        path: _path,
        interface: 'org.freedesktop.ReserveDevice1',
        name: 'RequestRelease',
        values: [DBusInt32(priority)],
        replySignature: DBusSignature('b'),
      )).returnValues.single.asBoolean();
      expect(await ask(0), isFalse);
      expect(lost, 0);
      expect(await ask(100), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(lost, 1);
      expect(await other.getNameOwner(_name), isNull);
    });
  }, skip: noLinux);
}
