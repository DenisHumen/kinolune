// SPDX-License-Identifier: MPL-2.0

import 'dart:developer' show Timeline;
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// The process start in [Timeline.now] microseconds (monotonic clock, the
/// one of the engine's frame timings); now when it cannot be read (macOS,
/// iOS: the time then counts from the first line of `main`).
int processStartMicros() {
  final now = Timeline.now;
  try {
    if (Platform.isWindows) return now - _windowsAgeMicros();
    if (Platform.isLinux || Platform.isAndroid) {
      // Field 22 of /proc/self/stat: the start in clock ticks after boot
      // (USER_HZ = 100 on Linux and Android). The command name (field 2)
      // may hold spaces: split after its closing parenthesis.
      final stat = File('/proc/self/stat').readAsStringSync();
      final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
      final startMs = int.parse(fields[22 - 3]) * 10;
      // /proc/uptime is the boot clock; shift onto the monotonic one.
      final uptimeMs =
          double.parse(
            File('/proc/uptime').readAsStringSync().split(' ').first,
          ) *
          1000;
      return now - ((uptimeMs - startMs) * 1000).round();
    }
  } catch (_) {
    // Not readable: count from here.
  }
  return now;
}

/// How long this process has run, from `GetProcessTimes` (100 ns units).
int _windowsAgeMicros() {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final currentProcess = kernel
      .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
  final processTimes = kernel
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        ),
        int Function(
          int,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
          Pointer<Uint64>,
        )
      >('GetProcessTimes');
  final systemTime = kernel
      .lookupFunction<
        Void Function(Pointer<Uint64>),
        void Function(Pointer<Uint64>)
      >('GetSystemTimePreciseAsFileTime');
  final t = calloc<Uint64>(5);
  try {
    if (processTimes(currentProcess(), t, t + 1, t + 2, t + 3) == 0) return 0;
    systemTime(t + 4);
    final age = ((t + 4).value - t.value) ~/ 10;
    return age < 0 ? 0 : age;
  } finally {
    calloc.free(t);
  }
}
