// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/widgets.dart';

/// The size to draw a [video] in, for a [box] in pixels of the screen
/// (PLAY-DSK-010): the pixels the picture covers with [fit], and never more
/// than the video has. A 4K film in a Full HD window costs a quarter then.
Size textureSizeFor(Size video, Size box, BoxFit fit) {
  if (video.isEmpty || box.isEmpty || !box.isFinite) return video;
  final fitted = applyBoxFit(fit, video, box);
  // The part of the video that is seen covers [destination].
  final x = fitted.destination.width / fitted.source.width;
  final y = fitted.destination.height / fitted.source.height;
  double side(double v, double scale) =>
      scale >= 1 ? v : (v * scale).roundToDouble().clamp(1, v).toDouble();
  return Size(side(video.width, x), side(video.height, y));
}

/// Keeps the texture of a player at [textureSizeFor] the place it is shown
/// in. A new texture costs a frame, so a window being resized or a pinch
/// changes it only when the size has settled.
class TextureSizer {
  static const settle = Duration(milliseconds: 250);

  /// Told when [of] answers differently.
  VoidCallback? onChanged;
  Size? _box;
  BoxFit _fit = BoxFit.contain;
  Timer? _timer;
  bool _disposed = false;

  /// The place of the video, in pixels of the screen.
  set box(Size v) {
    if (v == _box) return;
    final first = _box == null;
    _box = v;
    _change(first ? Duration.zero : settle);
  }

  set fit(BoxFit v) {
    if (v == _fit) return;
    _fit = v;
    if (_box != null) _change(settle);
  }

  void _change(Duration after) {
    _timer?.cancel();
    if (!_disposed) _timer = Timer(after, () => onChanged?.call());
  }

  Size of(Size video) {
    final box = _box;
    return box == null ? video : textureSizeFor(video, box, _fit);
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
