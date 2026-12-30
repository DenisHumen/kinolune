// SPDX-License-Identifier: MPL-2.0
//
// AnimatedSize that may stand still (BUG-432).

import 'package:flutter/widgets.dart';

/// [AnimatedSize] for a [duration] that may be zero, which is what every
/// motion duration is under Reduce Motion.
///
/// Flutter's own one starts its animation in the middle of a layout; with
/// nothing to animate it ends there and then, and asks for a layout while
/// one is running: an error in a debug build, a size that lags in a release
/// one. With a zero [duration] the child is simply as large as it is.
class PaAnimatedSize extends StatefulWidget {
  /// Follows the size of [child] in [duration], or at once.
  const PaAnimatedSize({
    super.key,
    required this.duration,
    this.curve = Curves.linear,
    this.alignment = Alignment.center,
    this.child,
  });

  /// How long a change of size takes; zero: no animation.
  final Duration duration;

  /// The curve of the change.
  final Curve curve;

  /// The edge of [child] that stays in place.
  final AlignmentGeometry alignment;

  /// What changes its size.
  final Widget? child;

  @override
  State<PaAnimatedSize> createState() => _PaAnimatedSizeState();
}

class _PaAnimatedSizeState extends State<PaAnimatedSize> {
  // The child keeps its state when motion is switched off or on.
  final GlobalKey _child = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final child = switch (widget.child) {
      final c? => KeyedSubtree(key: _child, child: c),
      null => null,
    };
    if (widget.duration == Duration.zero) {
      return child ?? const SizedBox.shrink();
    }
    return AnimatedSize(
      duration: widget.duration,
      curve: widget.curve,
      alignment: widget.alignment,
      child: child,
    );
  }
}
