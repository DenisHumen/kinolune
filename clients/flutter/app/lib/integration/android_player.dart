// SPDX-License-Identifier: MPL-2.0

/// Which player plays videos on Android (PLAY-AND-003, ADR-NNNN).
enum AndroidPlayer {
  /// media_kit (libmpv) with the app's OSD.
  standard,

  /// Media3 (ExoPlayer) in a native Activity, beta.
  media3;

  /// `media3`; anything else is [standard].
  static AndroidPlayer fromName(String? name) =>
      name == media3.name ? media3 : standard;
}
