// SPDX-License-Identifier: MPL-2.0
//
// The colours of the TV mode (DSN-061, docs/design/tv-mode.md 2.4).

import 'package:flutter/painting.dart' show Color;

/// The colours of the TV mode. It is always dark and has none of its own:
/// colour comes from the film. The pairs of text and ground are checked in
/// `design/tokens/contrast.pairs.json`.
abstract final class TvColours {
  /// The bare room.
  static const room = Color(0xFF08080A);

  /// A matte surface: a row, a tile, a sheet at rest.
  static const matte = Color(0xFF141416);

  /// A key of the keyboard.
  static const key = Color(0xFF1F1F21);

  static const text = Color(0xFFF4F4F5);
  static const textSecond = Color(0xFFC7C7CC);

  /// Only on the bare room and on [matte], never on a picture or on glass.
  static const textThird = Color(0xFF96969C);

  /// White is the focus and nothing else.
  static const focus = Color(0xFFF4F4F5);
  static const onFocus = Color(0xFF08080A);
  static const onFocusSecond = Color(0xFF3A3A40);

  /// The lightest a ground may get under a caption, all of the light, the
  /// picture and the noise counted.
  static const captionCeiling = Color(0xFF4A4A4C);

  /// The weakest shade under words on a picture, of [room].
  static const pictureShade = .78;

  /// The weakest veil of glass with words on it, of [room]: one of [matte]
  /// would leave the second text at 4.7:1 over a white picture, not at 5.4:1.
  static const glassVeil = .74;
}
