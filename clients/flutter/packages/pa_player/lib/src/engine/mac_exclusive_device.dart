// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'exclusive_device.dart';

/// The device macOS plays to now.
@immutable
class MacOutput {
  const MacOutput({
    required this.uid,
    required this.transport,
    this.heldByAnother = false,
  });

  final String uid;

  /// How it is connected, a code of CoreAudio: `usb `, `bltn`, `blue`.
  final String transport;

  /// Another program owns it (hog mode).
  final bool heldByAnother;

  /// Bluetooth and AirPlay pack the sound anew, a device made of several
  /// others resamples it: owning one of them brings nothing.
  bool get direct =>
      !const {'blue', 'blea', 'airp', 'grup', 'fgrp'}.contains(transport);
}

/// macOS: libmpv takes the device into hog mode by itself and gives it the
/// rate of the file (`coreaudio_exclusive`). The device is named outright:
/// while it is owned, the system may call another one the default.
class MacExclusiveDevice implements ExclusiveDevice {
  MacExclusiveDevice({
    MacOutput? Function()? findOutput,
    bool Function(String uid)? connected,
    this.every = const Duration(seconds: 1),
  }) : _find = findOutput ?? CoreAudio.defaultOutput,
       _connected = connected ?? CoreAudio.connected;

  final MacOutput? Function() _find;
  final bool Function(String uid) _connected;

  /// How often to look whether the device is still plugged in: libmpv does
  /// not leave a device of its own that is gone.
  final Duration every;
  Timer? _watch;

  @override
  Future<Map<String, String>?> take({required void Function() onLost}) async {
    await give();
    try {
      final output = _find();
      if (output == null || !output.direct || output.heldByAnother) return null;
      _watch = Timer.periodic(every, (t) {
        if (_connected(output.uid)) return;
        t.cancel();
        onLost();
      });
      return {
        'audio-device': 'coreaudio/${output.uid}',
        'audio-exclusive': 'yes',
      };
    } catch (e) {
      debugPrint('pa_player: the audio device is not known: $e');
      return null;
    }
  }

  @override
  Map<String, String> get shared => const {
    'audio-exclusive': 'no',
    'audio-device': 'auto',
  };

  @override
  Future<void> give() async {
    _watch?.cancel();
    _watch = null;
  }

  @override
  Duration get linger => const Duration(milliseconds: 300);
}

typedef _GetNative =
    Int32 Function(
      Uint32 object,
      Pointer<Uint32> address,
      Uint32 qualifierSize,
      Pointer<Void> qualifier,
      Pointer<Uint32> size,
      Pointer<Void> data,
    );
typedef _Get =
    int Function(
      int object,
      Pointer<Uint32> address,
      int qualifierSize,
      Pointer<Void> qualifier,
      Pointer<Uint32> size,
      Pointer<Void> data,
    );

/// The few questions to CoreAudio's `AudioHardware.h`.
class CoreAudio {
  CoreAudio._();

  static const _system = 1; // kAudioObjectSystemObject
  static const _utf8 = 0x08000100; // kCFStringEncodingUTF8

  static final _process = DynamicLibrary.process();
  static final _audio = DynamicLibrary.open(
    '/System/Library/Frameworks/CoreAudio.framework/CoreAudio',
  );
  static final _core = DynamicLibrary.open(
    '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
  );
  static final _get = _audio.lookupFunction<_GetNative, _Get>(
    'AudioObjectGetPropertyData',
  );
  static final _malloc = _process
      .lookupFunction<
        Pointer<Void> Function(Size),
        Pointer<Void> Function(int)
      >('malloc');
  static final _free = _process
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  static final _release = _core
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('CFRelease');
  static final _cString = _core
      .lookupFunction<
        Bool Function(Pointer<Void>, Pointer<Uint8>, Long, Uint32),
        bool Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('CFStringGetCString');

  /// The default output; null when there is none.
  static MacOutput? defaultOutput() {
    final device = _number(_system, 'dOut');
    if (device == null || device == 0) return null;
    final uid = _string(device, 'uid ');
    if (uid == null) return null;
    final owner = _number(device, 'oink'); // kAudioDevicePropertyHogMode
    return MacOutput(
      uid: uid,
      transport: fourChars(_number(device, 'tran') ?? 0),
      heldByAnother: owner != null && owner != 0xFFFFFFFF && owner != pid,
    );
  }

  /// Whether the device is still there.
  static bool connected(String uid) => _devices().any(
    (d) => _string(d, 'uid ') == uid && _number(d, 'livn') != 0,
  );

  static List<int> _devices() =>
      _read(_system, 'dev#', 4 * 256, (data, size) {
        final ids = data.cast<Uint32>();
        return [for (var i = 0; i < size ~/ 4; i++) ids[i]];
      }) ??
      const [];

  static int? _number(int object, String property) =>
      _read(object, property, 4, (data, _) => data.cast<Uint32>().value);

  static String? _string(int object, String property) =>
      _read(object, property, sizeOf<Pointer<Void>>(), (data, _) {
        final text = data.cast<Pointer<Void>>().value;
        if (text == nullptr) return null;
        const room = 1024;
        final buffer = _malloc(room).cast<Uint8>();
        try {
          if (!_cString(text, buffer, room, _utf8)) return null;
          final bytes = buffer.asTypedList(room);
          return utf8.decode([...bytes.takeWhile((b) => b != 0)]);
        } finally {
          _free(buffer.cast());
          _release(text);
        }
      });

  static T? _read<T>(
    int object,
    String property,
    int room,
    T? Function(Pointer<Void> data, int size) use,
  ) {
    // AudioObjectPropertyAddress, the size, then the data.
    final memory = _malloc(16 + room);
    try {
      final head = memory.cast<Uint32>();
      head[0] = code(property);
      head[1] = code('glob');
      head[2] = 0;
      head[3] = room;
      final size = head + 3, data = (head + 4).cast<Void>();
      final status = _get(object, head, 0, nullptr, size, data);
      return status == 0 ? use(data, size.value) : null;
    } finally {
      _free(memory);
    }
  }

  /// `usb ` as the number Apple's headers write as `'usb '`.
  @visibleForTesting
  static int code(String four) =>
      four.codeUnits.fold(0, (all, c) => all << 8 | c);

  @visibleForTesting
  static String fourChars(int code) => String.fromCharCodes([
    for (var shift = 24; shift >= 0; shift -= 8) code >> shift & 0xFF,
  ]);
}
