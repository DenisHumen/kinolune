// SPDX-License-Identifier: MPL-2.0
//
// UI-080: the fold of a half-open iPhone Duo. The app puts it into
// MediaQuery.displayFeatures (lib/platform/device_fold.dart), so Flutter's own
// dialogs, sheets and menus keep off it; what the app lays out itself asks
// [PaFold] and [PaFoldPane].

import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The fold across the whole window of a half-open device.
@immutable
class PaFold {
  const PaFold._(this.bounds, this.window, {required this.horizontal});

  /// The strip that holds nothing to read or press.
  final Rect bounds;
  final Size window;

  /// The fold runs from left to right (a laptop); otherwise from top to
  /// bottom (a book).
  final bool horizontal;

  /// The part above the fold, or left of it.
  Rect get first => horizontal
      ? Rect.fromLTRB(0, 0, window.width, bounds.top)
      : Rect.fromLTRB(0, 0, bounds.left, window.height);

  /// The part below the fold, or right of it.
  Rect get second => horizontal
      ? Rect.fromLTRB(0, bounds.bottom, window.width, window.height)
      : Rect.fromLTRB(bounds.right, 0, window.width, window.height);

  /// The part with [point]; on the fold itself the nearer one.
  Rect at(Offset point) {
    final before =
        horizontal ? point.dy < bounds.center.dy : point.dx < bounds.center.dx;
    return before ? first : second;
  }

  /// The fold of the window of [context]; null while the device is flat or
  /// closed, and in a dialog, which already lies beside the fold. Only on
  /// iOS: Android foldables keep their layout.
  static PaFold? of(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return null;
    final features = MediaQuery.maybeDisplayFeaturesOf(context);
    if (features == null || features.isEmpty) return null;
    return find(features, MediaQuery.sizeOf(context));
  }

  /// The first half-open fold of [features] that divides [window].
  static PaFold? find(List<DisplayFeature> features, Size window) {
    for (final f in features) {
      if (f.type != DisplayFeatureType.fold &&
          f.type != DisplayFeatureType.hinge) {
        continue;
      }
      if (f.state != DisplayFeatureState.postureHalfOpened) continue;
      final b = f.bounds;
      if (b.left <= 0 &&
          b.right >= window.width &&
          b.top > 0 &&
          b.bottom < window.height) {
        return PaFold._(b, window, horizontal: true);
      }
      if (b.top <= 0 &&
          b.bottom >= window.height &&
          b.left > 0 &&
          b.right < window.width) {
        return PaFold._(b, window, horizontal: false);
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is PaFold && other.bounds == bounds && other.window == window;

  @override
  int get hashCode => Object.hash(bounds, window);
}

/// Which side of the fold a [PaFoldPane] takes.
enum PaFoldSide { first, second }

/// Keeps [child] on one side of the fold; without a fold it has the whole
/// room. The tree has one shape either way, so the child keeps its state (a
/// playing film) while the device folds.
///
/// Only a pane as large as the window moves: a player in a part of it (beside
/// a chat) is placed by whoever divides the window.
class PaFoldPane extends StatelessWidget {
  const PaFoldPane({super.key, required this.side, required this.child});

  final PaFoldSide side;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          final data = MediaQuery.of(context);
          final fold = box.biggest == data.size ? PaFold.of(context) : null;
          final pane = switch (side) {
            PaFoldSide.first => fold?.first,
            PaFoldSide.second => fold?.second,
          };
          return Padding(
            padding: pane == null
                ? EdgeInsets.zero
                : EdgeInsets.fromLTRB(
                    pane.left,
                    pane.top,
                    data.size.width - pane.right,
                    data.size.height - pane.bottom,
                  ),
            child: MediaQuery(
              data: pane == null
                  ? data
                  : data.removeDisplayFeatures(pane).copyWith(size: pane.size),
              child: child,
            ),
          );
        },
      );
}
