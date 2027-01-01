// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'exclusive_device.dart';

/// Android 14 and later: a USB DAC takes the music unchanged, if the stream
/// has exactly the rate and format the system was asked for (MUS-009). The
/// Kotlin side is `BitPerfectChannel`; libmpv plays through `aaudio`, the
/// only output of its own that offers more than 16 bits.
class AndroidExclusiveDevice implements ExclusiveDevice {
  AndroidExclusiveDevice({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'app.kinolune/bit_perfect';
  final MethodChannel _channel;

  /// Whether this Android can do it, after [probe].
  static bool get available => _available;
  static bool _available = false;

  /// Asks the system once, before the settings are shown.
  static Future<bool> probe({MethodChannel? channel}) async {
    try {
      return _available =
          await (channel ?? const MethodChannel(channelName)).invokeMethod(
            'available',
          ) ??
          false;
    } on PlatformException catch (e) {
      debugPrint('pa_player: bit-perfect output: $e');
    } on MissingPluginException {
      // No native side (tests).
    }
    return _available = false;
  }

  @override
  bool get perFormat => true;

  @override
  Future<Map<String, String>?> take({
    required void Function() onLost,
    AudioShape? shape,
  }) async {
    final bits = shape?.wholeBits;
    if (shape == null || bits == null || shape.channels != 'stereo') {
      await give();
      return null;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'lost') onLost();
    });
    try {
      final format = await _channel.invokeMethod<String>('take', {
        'rate': shape.sampleRate,
        'bits': bits,
      });
      if (format == null) return null;
      return {'aaudio-pcm-format': format, 'audio-device': 'aaudio'};
    } on PlatformException catch (e) {
      debugPrint('pa_player: bit-perfect output: $e');
    } on MissingPluginException {
      // No native side (tests).
    }
    return null;
  }

  @override
  Map<String, String> get shared => const {
    'audio-device': 'auto',
    'aaudio-pcm-format': 'auto',
  };

  @override
  Future<void> give() async {
    try {
      await _channel.invokeMethod<void>('give');
    } on PlatformException catch (e) {
      debugPrint('pa_player: bit-perfect output: $e');
    } on MissingPluginException {
      // No native side (tests).
    }
  }

  /// DSD goes out as PCM here: DoP is for the desktops.
  @override
  List<int> takesRates(List<int> wanted) => const [];

  @override
  Duration get linger => const Duration(milliseconds: 300);
}
