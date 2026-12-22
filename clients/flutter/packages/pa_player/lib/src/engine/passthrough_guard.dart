// SPDX-License-Identifier: MPL-2.0

/// Notices that the audio device refuses passthrough (PLAY-DSK-004): it can
/// change under a playing film (headphones plugged in). libmpv 0.42 on
/// Windows is then left without an audio output and the film stands still;
/// decoding instead brings back both the sound and the picture.
class PassthroughGuard {
  /// The codecs that go out untouched now (mpv `audio-spdif`).
  String codecs = '';

  /// One mpv log message. [about] is true for one that is about the device
  /// refusing the format, not about the file; [decode] once it is time to
  /// decode, and [codecs] is empty from then on.
  ({bool about, bool decode}) onLog({
    required String prefix,
    required String text,
  }) {
    final output = prefix == 'ao' || prefix.startsWith('ao/');
    if (!output || codecs.isEmpty) return (about: false, decode: false);
    final decode = text.contains('Failed to initialize audio driver');
    if (decode) codecs = '';
    return (about: true, decode: decode);
  }
}
