// SPDX-License-Identifier: MPL-2.0

/// Exclusive audio output (MUS-009): while music plays, libmpv owns the
/// device, the system mixes and resamples nothing. This class decides when
/// to own it, and tells whether the samples really arrive unchanged; how it
/// is owned is `ExclusiveDevice`.
class ExclusiveOutput {
  /// The user's switch ([AudioProfile.exclusive]).
  bool wanted = false;

  /// Linux, a film: the audio track goes to the receiver untouched
  /// (PLAY-DSK-004), past the sound server. A pause does not end it: the
  /// receiver would have to find the format anew.
  bool passthrough = false;

  /// Playback goes on: a paused player gives the device back, so that a
  /// film or another app has sound.
  bool playing = true;

  /// The device was refused for this playback: it is busy, or the user does
  /// not let apps take it. libmpv is then left without sound and stands
  /// still, so the shared output takes over until the user starts something.
  bool _refused = false;

  /// Whether the player should own the device now.
  bool get active => (wanted && playing || passthrough) && !_refused;

  /// The user starts something: the device may be free by now.
  void retry() => _refused = false;

  /// The device is not to be had for this playback.
  void refuse() => _refused = true;

  /// One mpv log message; true when the shared output has to take over.
  bool refusedBy({required String prefix, required String text}) {
    // ALSA: the DAC was unplugged. libmpv asks it again and again and stands
    // still; the words after the colon are in the language of the system.
    final gone = prefix == 'ao/alsa' && text.contains('snd_pcm_status:');
    final closed =
        prefix == 'ao' && text.contains('Failed to initialize audio driver');
    if (!active || !gone && !closed) return false;
    return _refused = true;
  }

  /// The properties [unchanged] needs, all but the first two in pairs.
  static const properties = [
    'current-ao',
    'af',
    'audio-params/samplerate',
    'audio-out-params/samplerate',
    'audio-params/channels',
    'audio-out-params/channels',
    'audio-params/format',
    'audio-out-params/format',
  ];

  /// The samples reach the device as decoded: same rate and channels, no
  /// filter, and a sample format that holds every bit. Volume and gain are
  /// the player's to check.
  static bool unchanged(Map<String, String> p) {
    String v(String name) => p[name] ?? '';
    if (v('current-ao').isEmpty || v('af').isNotEmpty) return false;
    for (final what in ['samplerate', 'channels']) {
      final decoded = v('audio-params/$what');
      if (decoded.isEmpty || decoded != v('audio-out-params/$what')) {
        return false;
      }
    }
    return _holds(v('audio-out-params/format'), v('audio-params/format'));
  }

  /// The output is open and something in it alters the samples. Between two
  /// tracks nothing is known, which is neither this nor [unchanged].
  static bool changed(Map<String, String> p) =>
      !unchanged(p) &&
      properties
          .where((name) => name != 'af')
          .every((name) => (p[name] ?? '').isNotEmpty);

  /// How many bits of a sample the output format [out] keeps. [packed]:
  /// Android's 24 bits in three bytes, which mpv calls `s32`.
  static int exactBits(String out, {bool packed = false}) =>
      packed || out.startsWith('float') ? 24 : 32;

  /// Whether the format [out] keeps every sample of [decoded]. Planar
  /// (`s16p`) and interleaved (`s16`) samples are the same numbers.
  static bool _holds(String out, String decoded) {
    String plain(String f) =>
        f.endsWith('p') ? f.substring(0, f.length - 1) : f;
    const bits = {'s16': 16, 's32': 32, 's64': 64};
    final o = plain(out), d = plain(decoded);
    if (o.isEmpty) return false;
    if (o == d) return true;
    // CoreAudio takes floats, which keep 24 bits of a whole number
    // ([exactBits]).
    if (o == 'float') return bits.containsKey(d);
    final wide = bits[o], narrow = bits[d];
    return wide != null && narrow != null && wide >= narrow;
  }
}
