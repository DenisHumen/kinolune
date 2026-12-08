// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';

/// Dark look of the player (01-product-ux-design §4: glass/thin for OSD,
/// motion/osd 0.25 s, auto-hide after 4 s) in the colours of the v2 palette
/// №12 «Бордо и графит» (DSN-030, design/tokens/palettes/
/// bordeaux-graphite.tokens.json, dark): the player is always dark, so it
/// keeps the dark roles; panels are drawn with `PaGlass` from pa_design.
abstract final class PaTokens {
  /// `bg.base`.
  static const Color bg = Color(0xFF161214);

  /// `bg.elevated`.
  static const Color surface = Color(0xFF251C1F);

  /// `glass.thin.fallback`: a veil without blur.
  static const Color glass = Color(0xB3251C1F);

  /// `dialog.bg`: panels that must hide what is under them.
  static const Color glassStrong = Color(0xF2251C1F);

  /// `text.primary`.
  static const Color text = Color(0xFFEFE6E6);

  /// `text.secondary`.
  static const Color textSecondary = Color(0xFFA3949A);

  /// `accent.default`.
  static const Color accent = Color(0xFFC27580);

  /// `state.progress-track`.
  static const Color track = Color(0x3DEFE6E6);

  /// `focus.fill`: the focused control is filled with it.
  static const Color focusRing = Color(0xFFEFE6E6);

  /// `focus.label`: text and icons on [focusRing].
  static const Color focusLabel = Color(0xFF161214);

  /// Chapter ticks on the scrubber: dark gaps cut into the bar.
  static const Color chapterMark = Color(0xB30E0B0D);

  static const Duration osdFade = Duration(milliseconds: 250);
  static const Duration osdAutoHide = Duration(seconds: 4);
  static const double radius = 14;

  /// Radius of the OSD's glass panels and bars (`shape.panel`).
  static const double panelRadius = 24;
}

/// "1:02:03" / "4:05".
String formatDuration(Duration d) {
  final neg = d.isNegative;
  d = d.abs();
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  final ss = s.toString().padLeft(2, '0');
  final body = h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
  return neg ? '-$body' : body;
}
