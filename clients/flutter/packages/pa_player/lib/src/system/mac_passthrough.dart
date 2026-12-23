// SPDX-License-Identifier: MPL-2.0
import '../engine/mac_exclusive_device.dart';

/// What the receiver behind the default output of a Mac takes untouched
/// (PLAY-DSK-004), as mpv's `audio-spdif`.
class MacPassthrough {
  const MacPassthrough._();

  /// Asked before a film opens.
  static Future<String> ask() async => codecs(CoreAudio.ac3Rates());

  /// CoreAudio names one encoded format, AC-3, and says nothing of the
  /// others. A TV without DTS would answer it with noise or silence, so
  /// everything else is decoded. The sound of films is 48 kHz.
  static String codecs(Set<double> ac3Rates) =>
      ac3Rates.contains(48000) ? 'ac3' : '';
}
