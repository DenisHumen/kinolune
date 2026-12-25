// SPDX-License-Identifier: MPL-2.0
//
// Where the own music engine plays (MUS-011).

import 'package:flutter/services.dart';

import '../engine/equalizer.dart';

/// The engine's output for native code: `pull(output, frames, count)` fills
/// interleaved samples, `release(output)` gives the output back.
typedef PcmSource = ({int output, int pull, int release});

/// A device output that pulls the samples of a [PcmSource] by itself.
abstract interface class PcmOutput {
  /// The rate the device plays at now.
  Future<int> sampleRate();

  /// Plays [source] from now on; it belongs to the output then.
  Future<void> attach(
    PcmSource source, {
    required int sampleRate,
    required int channels,
  });

  /// Takes the audio session (iPhone, iPad) and starts pulling.
  Future<void> start();

  /// Stops pulling.
  Future<void> stop();

  Future<void> setEqualizer(Equalizer equalizer);

  /// The output is gone and cannot be started again (its message).
  set onLost(void Function(String message)? listener);

  Future<void> detach();
}

/// iPhone, iPad and Mac: `AudioOutputChannel` of `pa_media_session`, an
/// `AVAudioEngine` with an `AVAudioSourceNode`.
///
/// It takes the audio session but never reacts to calls and headphones: that
/// is the same package's media session, which sends pause and play here
/// through `SystemMediaSession`.
class ApplePcmOutput implements PcmOutput {
  ApplePcmOutput() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'lost') _onLost?.call('${call.arguments}');
    });
  }

  static const _channel = MethodChannel('app.kinolune/audio_output');

  void Function(String message)? _onLost;

  @override
  set onLost(void Function(String message)? listener) => _onLost = listener;

  @override
  Future<int> sampleRate() async =>
      await _channel.invokeMethod<int>('sampleRate') ?? 48000;

  @override
  Future<void> attach(
    PcmSource source, {
    required int sampleRate,
    required int channels,
  }) => _channel.invokeMethod('attach', {
    'output': source.output,
    'pull': source.pull,
    'release': source.release,
    'sampleRate': sampleRate,
    'channels': channels,
  });

  @override
  Future<void> start() => _channel.invokeMethod('start');

  @override
  Future<void> stop() => _channel.invokeMethod('stop');

  @override
  Future<void> setEqualizer(Equalizer equalizer) => _channel.invokeMethod(
    'equalizer',
    equalizer.active
        ? {
            'frequencies': [for (final f in Equalizer.bands) f.toDouble()],
            'gains': equalizer.bandGains,
            'preamp': equalizer.preampDb.clamp(-12, 12).toDouble(),
            'limited': equalizer.boosts,
          }
        : const <String, Object?>{},
  );

  @override
  Future<void> detach() => _channel.invokeMethod('detach');
}
