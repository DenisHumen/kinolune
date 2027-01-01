// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'android_exclusive_device.dart';
import 'mac_exclusive_device.dart';

/// The samples as they are decoded, by mpv's names.
@immutable
class AudioShape {
  const AudioShape({
    required this.sampleRate,
    required this.channels,
    required this.format,
  });

  final int sampleRate;

  /// `stereo`, `mono`, `5.1`.
  final String channels;

  /// `s16`, `s32p`, `floatp`.
  final String format;

  /// The depth of whole-number samples: 16, or 32 for all that is deeper.
  /// Null for floats, which a lossy file gives.
  int? get wholeBits => switch (format) {
    's16' || 's16p' => 16,
    's32' || 's32p' => 32,
    _ => null,
  };

  @override
  bool operator ==(Object other) =>
      other is AudioShape &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.format == format;

  @override
  int get hashCode => Object.hash(sampleRate, channels, format);

  @override
  String toString() => 'AudioShape($sampleRate, $channels, $format)';
}

/// How a system hands an audio device to one player (MUS-009).
abstract interface class ExclusiveDevice {
  /// WASAPI on Windows, CoreAudio on a Mac, ALSA on Linux where the sound
  /// server says which device is the default one, a USB DAC on Android 14.
  static ExclusiveDevice forThisSystem() {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return const MpvExclusiveDevice();
    }
    if (Platform.isLinux) return LinuxExclusiveDevice();
    if (Platform.isMacOS) return MacExclusiveDevice();
    if (Platform.isAndroid) return AndroidExclusiveDevice();
    return const MpvExclusiveDevice();
  }

  /// The device is taken for one format: [take] has to know the samples, and
  /// is called again when they change.
  bool get perFormat;

  /// The mpv properties that open the device for this player alone, or null
  /// when it is not to be had. [onLost]: another program needs it more.
  /// [shape] is given where the device is [perFormat].
  Future<Map<String, String>?> take({
    required void Function() onLost,
    AudioShape? shape,
  });

  /// The mpv properties of the shared output.
  Map<String, String> get shared;

  /// The device is free again, after [shared] is set.
  Future<void> give();

  /// Those of [wanted] that the device this player has taken plays in stereo
  /// with 24 bits or more (MUS-010). Null: only the system itself can say.
  List<int>? takesRates(List<int> wanted);

  /// How long a silent player keeps the device. A new track, too, starts
  /// with a short «not playing».
  Duration get linger;
}

/// libmpv does it all by itself.
class MpvExclusiveDevice implements ExclusiveDevice {
  const MpvExclusiveDevice();

  @override
  bool get perFormat => false;

  @override
  Future<Map<String, String>?> take({
    required void Function() onLost,
    AudioShape? shape,
  }) async => const {'audio-exclusive': 'yes'};

  @override
  Map<String, String> get shared => const {'audio-exclusive': 'no'};

  @override
  Future<void> give() async {}

  @override
  List<int>? takesRates(List<int> wanted) => null;

  @override
  Duration get linger => const Duration(milliseconds: 300);
}

/// The ALSA device behind the default output of PipeWire or PulseAudio.
@immutable
class AlsaOutput {
  const AlsaOutput({
    required this.card,
    required this.pcm,
    this.declared = const [],
  });

  /// The number of the sound card.
  final int card;

  /// Its ALSA name: `hw:1,0`, or `iec958:1` and `hdmi:1,0`, which also mark
  /// the digital signal as sound. Not `front:1`: many cards put a software
  /// volume behind it.
  final String pcm;

  /// The formats the user told the desktop the S/PDIF device takes
  /// (PipeWire's `iec958.codecs`: `PCM`, `AC3`, `DTS`).
  final List<String> declared;

  static AlsaOutput? _from(
    Map<dynamic, dynamic> props, {
    List<String> declared = const [],
  }) {
    final card = int.tryParse('${props['alsa.card']}');
    if (card == null) return null; // Bluetooth, network
    final device = props['alsa.device'] ?? props['api.alsa.pcm.device'];
    // A use case profile prefixes the name with a handle of its process.
    final path = '${props['api.alsa.path'] ?? ''}'.replaceFirst(
      RegExp(r'^_ucm[0-9A-Fa-f]+\.'),
      '',
    );
    final direct = RegExp(r'^(hw|iec958|hdmi):').hasMatch(path);
    return AlsaOutput(
      card: card,
      pcm: direct ? path : 'hw:$card,${int.tryParse('$device') ?? 0}',
      declared: declared,
    );
  }

  /// The default sink in the output of `pw-dump`.
  static AlsaOutput? fromPipeWire(String json) {
    final objects = [
      for (final o in jsonDecode(json) as List)
        if (o is Map) o,
    ];
    String? name;
    for (final o in objects) {
      for (final m in (o['metadata'] as List?) ?? const []) {
        if (m is Map && m['key'] == 'default.audio.sink') {
          final value = m['value'];
          if (value is Map) name = value['name'] as String?;
        }
      }
    }
    if (name == null) return null;
    for (final o in objects) {
      final info = o['info'];
      final props = info is Map ? info['props'] : null;
      if (props is Map &&
          props['node.name'] == name &&
          props['media.class'] == 'Audio/Sink') {
        final params = (info as Map)['params'];
        return _from(
          props,
          declared: [
            for (final p
                in (params is Map ? params['Props'] as List? : null) ??
                    const [])
              if (p is Map)
                for (final c in (p['iec958Codecs'] as List?) ?? const []) '$c',
          ],
        );
      }
    }
    return null;
  }

  /// The sink [name] in the output of `pactl --format=json list sinks`.
  static AlsaOutput? fromPulse(String json, String name) {
    for (final s in jsonDecode(json) as List) {
      if (s is Map && s['name'] == name && s['properties'] is Map) {
        return _from(s['properties'] as Map);
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is AlsaOutput && other.card == card && other.pcm == pcm;

  @override
  int get hashCode => Object.hash(card, pcm);

  @override
  String toString() => 'AlsaOutput($card, $pcm)';
}

/// Linux: the sound server is asked to let go of the card, by the protocol
/// JACK uses for it (`org.freedesktop.ReserveDevice1`, which WirePlumber and
/// PulseAudio follow), then libmpv plays to ALSA directly. The reservation
/// is a D-Bus name: should the app die, the card goes back by itself.
class LinuxExclusiveDevice implements ExclusiveDevice {
  LinuxExclusiveDevice({
    Future<AlsaOutput?> Function()? findOutput,
    this.shortest = const Duration(milliseconds: 1500),
    bool Function(int card) busy = heldByAnother,
    DBusClient Function()? bus,
  }) : _find = findOutput ?? defaultOutput,
       _busy = busy,
       _bus = bus ?? DBusClient.session;

  final Future<AlsaOutput?> Function() _find;
  final bool Function(int card) _busy;
  final DBusClient Function() _bus;
  DBusClient? _client;
  String? _reserved;
  int? _card;
  final _held = Stopwatch();

  /// WirePlumber needs a moment to put the card away; asked for it back
  /// before that, it loses the card until the next login.
  final Duration shortest;

  /// Whether this desktop can tell the device and share it: not in a
  /// sandbox, and not without a sound server.
  static bool get available => debugAvailable ?? _available;

  /// For tests; null asks the system.
  @visibleForTesting
  static bool? debugAvailable;

  static final bool _available =
      Platform.isLinux &&
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      Platform.environment.containsKey('DBUS_SESSION_BUS_ADDRESS') &&
      (_installed('pw-dump') || _installed('pactl'));

  static bool _installed(String program) => (Platform.environment['PATH'] ?? '')
      .split(':')
      .any((d) => d.isNotEmpty && File('$d/$program').existsSync());

  /// The device behind the default output; null for Bluetooth and the like.
  static Future<AlsaOutput?> defaultOutput() async {
    // PulseAudio may run where PipeWire's tools are installed, too.
    try {
      final out = await _run('pw-dump', const []);
      final found = out == null ? null : AlsaOutput.fromPipeWire(out);
      if (found != null) return found;
    } on FormatException catch (e) {
      debugPrint('pa_player: pw-dump: $e');
    }
    try {
      final name = (await _run('pactl', const ['get-default-sink']))?.trim();
      final sinks = await _run('pactl', const [
        '--format=json',
        'list',
        'sinks',
      ]);
      if (name == null || sinks == null) return null;
      return AlsaOutput.fromPulse(sinks, name);
    } on FormatException catch (e) {
      debugPrint('pa_player: pactl: $e');
      return null;
    }
  }

  static Future<String?> _run(String program, List<String> args) async {
    if (!_installed(program)) return null;
    final p = await Process.start(program, args);
    final timeout = Timer(const Duration(seconds: 3), p.kill);
    try {
      final out = p.stdout.transform(utf8.decoder).join();
      unawaited(p.stderr.drain<void>());
      return await p.exitCode == 0 ? await out : null;
    } finally {
      timeout.cancel();
    }
  }

  /// Another program plays straight to [card], past the sound server. The
  /// server must keep the card then: it would not get it back while that
  /// program holds it, and the desktop would be left without sound.
  @visibleForTesting
  static bool heldByAnother(int card, {String proc = '/proc'}) {
    try {
      for (final pcm in Directory('$proc/asound/card$card').listSync()) {
        if (!RegExp(r'/pcm\d+p$').hasMatch(pcm.path)) continue;
        for (final sub in Directory(pcm.path).listSync()) {
          final status = File('${sub.path}/status');
          if (!status.existsSync()) continue;
          final owner = RegExp(
            r'owner_pid\s*:\s*(\d+)',
          ).firstMatch(status.readAsStringSync())?[1];
          if (owner != null && !_isSoundServer(owner, proc)) return true;
        }
      }
    } on FileSystemException catch (e) {
      debugPrint('pa_player: $e');
    }
    return false;
  }

  /// [thread] of PipeWire or PulseAudio.
  static bool _isSoundServer(String thread, String proc) {
    try {
      final process = RegExp(
        r'^Tgid:\s*(\d+)',
        multiLine: true,
      ).firstMatch(File('$proc/$thread/status').readAsStringSync())?[1];
      final name = File('$proc/$process/comm').readAsStringSync().trim();
      return const {'pipewire', 'wireplumber', 'pulseaudio'}.contains(name);
    } on FileSystemException {
      return true; // It has just ended.
    }
  }

  static const _interface = 'org.freedesktop.ReserveDevice1';

  @override
  bool get perFormat => false;

  @override
  Future<Map<String, String>?> take({
    required void Function() onLost,
    AudioShape? shape,
  }) async {
    await give();
    try {
      final output = await _find();
      if (output == null || _busy(output.card)) return null;
      final client = _client = _bus();
      if (!await _reserve(client, output, onLost)) {
        await give();
        return null;
      }
      _card = output.card;
      return {'audio-device': 'alsa/${output.pcm}'};
    } catch (e) {
      debugPrint('pa_player: the audio device is not reserved: $e');
      await give();
      return null;
    }
  }

  Future<bool> _reserve(
    DBusClient client,
    AlsaOutput output,
    void Function() onLost,
  ) async {
    final name = '$_interface.Audio${output.card}';
    final path = DBusObjectPath(
      '/org/freedesktop/ReserveDevice1/Audio${output.card}',
    );
    if (await client.getNameOwner(name) != null) {
      try {
        final reply = await client.callMethod(
          destination: name,
          path: path,
          interface: _interface,
          name: 'RequestRelease',
          values: const [DBusInt32(DeviceReservation.priority)],
          replySignature: DBusSignature('b'),
        );
        if (!reply.returnValues.single.asBoolean()) return false;
      } on DBusServiceUnknownException {
        // Its owner has just left.
      }
    }
    await client.registerObject(
      DeviceReservation(path, output.pcm, () {
        unawaited(give());
        onLost();
      }),
    );
    final got = await client.requestName(
      name,
      flags: {
        DBusRequestNameFlag.allowReplacement,
        DBusRequestNameFlag.replaceExisting,
        DBusRequestNameFlag.doNotQueue,
      },
    );
    if (got != DBusRequestNameReply.primaryOwner) return false;
    _reserved = name;
    _held
      ..reset()
      ..start();
    return true;
  }

  @override
  List<int> takesRates(List<int> wanted) => switch (_card) {
    final card? => usbRates(card, wanted),
    null => const [],
  };

  /// What a USB device says about itself (`/proc/asound/card1/stream0`).
  /// Nothing for the others: DACs that know DoP are USB ones.
  @visibleForTesting
  static List<int> usbRates(
    int card,
    List<int> wanted, {
    String proc = '/proc',
  }) {
    try {
      final streams = [
        for (final f in Directory('$proc/asound/card$card').listSync())
          if (RegExp(r'[/\\]stream\d+$').hasMatch(f.path))
            File(f.path).readAsStringSync(),
      ];
      return [
        for (final rate in wanted)
          if (streams.any((s) => usbStreamTakes(s, rate))) rate,
      ];
    } on FileSystemException catch (e) {
      debugPrint('pa_player: $e');
      return const [];
    }
  }

  /// Whether one of the playback settings in [stream] is stereo at [rate]
  /// with 24 bits or more.
  @visibleForTesting
  static bool usbStreamTakes(String stream, int rate) {
    final playback = stream.split('Capture:').first;
    for (final setting in playback.split(RegExp(r'Altset \d+')).skip(1)) {
      String value(String name) =>
          RegExp('$name:(.*)').firstMatch(setting)?[1]?.trim() ?? '';
      if (!RegExp(r'\bS(24|32)_').hasMatch(value('Format'))) continue;
      if (value('Channels') != '2') continue;
      final rates = value('Rates');
      final numbers = [
        for (final n in RegExp(r'\d+').allMatches(rates)) int.parse(n[0]!),
      ];
      // «44100, 48000, 176400» or «8000 - 192000 (continuous)».
      if (rates.contains('continuous')
          ? numbers.length == 2 && numbers[0] <= rate && rate <= numbers[1]
          : numbers.contains(rate)) {
        return true;
      }
    }
    return false;
  }

  @override
  Map<String, String> get shared => const {'audio-device': 'auto'};

  @override
  Future<void> give() async {
    final client = _client, name = _reserved;
    _client = _reserved = null;
    _card = null;
    if (client == null) return;
    try {
      if (name != null) {
        final rest = shortest - _held.elapsed;
        if (rest > Duration.zero) await Future<void>.delayed(rest);
        await client.releaseName(name);
      }
    } catch (e) {
      debugPrint('pa_player: the audio device is not released: $e');
    } finally {
      await client.close();
    }
  }

  /// Longer than on Windows: the desktop shows its output go and come.
  @override
  Duration get linger => const Duration(seconds: 1);
}

/// What others see of the reservation and call to end it.
class DeviceReservation extends DBusObject {
  DeviceReservation(super.path, this.device, this.onRelease);

  /// Above the sound servers (−20 and 0), as a program the user started.
  static const priority = 10;

  final String device;
  final void Function() onRelease;

  Map<String, DBusValue> get _properties => {
    'Priority': const DBusInt32(priority),
    'ApplicationName': const DBusString('Kinolune'),
    'ApplicationDeviceName': DBusString(device),
  };

  @override
  List<DBusIntrospectInterface> introspect() => [
    DBusIntrospectInterface(
      LinuxExclusiveDevice._interface,
      methods: [
        DBusIntrospectMethod(
          'RequestRelease',
          args: [
            DBusIntrospectArgument(
              DBusSignature('i'),
              DBusArgumentDirection.in_,
              name: 'priority',
            ),
            DBusIntrospectArgument(
              DBusSignature('b'),
              DBusArgumentDirection.out,
              name: 'result',
            ),
          ],
        ),
      ],
      properties: [
        for (final p in _properties.entries)
          DBusIntrospectProperty(
            p.key,
            p.value.signature,
            access: DBusPropertyAccess.read,
          ),
      ],
    ),
  ];

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != LinuxExclusiveDevice._interface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    if (methodCall.name != 'RequestRelease') {
      return DBusMethodErrorResponse.unknownMethod();
    }
    if (methodCall.signature != DBusSignature('i')) {
      return DBusMethodErrorResponse.invalidArgs();
    }
    final gives = methodCall.values.single.asInt32() > priority;
    // After the answer is out.
    if (gives) Timer(const Duration(milliseconds: 50), onRelease);
    return DBusMethodSuccessResponse([DBusBoolean(gives)]);
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final value = interface == LinuxExclusiveDevice._interface
        ? _properties[name]
        : null;
    return value == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(
        interface == LinuxExclusiveDevice._interface ? _properties : const {},
      );
}
