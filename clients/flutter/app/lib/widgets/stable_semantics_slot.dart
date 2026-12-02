// SPDX-License-Identifier: MPL-2.0
//
// A place in the semantics tree for content that shows up later (UI-059).
//
// The Flutter embedder for Linux (AT-SPI, what Orca reads) adds a
// semantics node that appears after the first frame to the end of its
// parent's children, whatever its place in the reading order
// (`fl_accessible_node_set_children` in the engine). A card that shows up
// later in the middle of a page is then read after everything else.
// [StableSemanticsSlot] keeps one node in its place from the first frame —
// empty while the content is hidden — so the content arrives as that
// node's children, in order. A new [phase] builds the content anew, so its
// own children are added in order too (a node kept across a change would
// stay where it was and the new ones would go after it).

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Keeps a semantics node in place for [child], also while [child] is
/// empty. Change [phase] when [child] changes as a whole (another card).
class StableSemanticsSlot extends StatelessWidget {
  const StableSemanticsSlot({super.key, required this.child, this.phase});

  final Widget child;

  /// What [child] shows now; a new value replaces the whole subtree.
  final Object? phase;

  @override
  Widget build(BuildContext context) => _Slot(
    child: KeyedSubtree(key: ValueKey(phase), child: child),
  );
}

class _Slot extends SingleChildRenderObjectWidget {
  const _Slot({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => RenderStableSlot();
}

/// A semantics container that is never dropped from the tree: the
/// framework drops nodes with an empty rect, so an empty slot still
/// reports a 1×1 rect (it takes no space in the layout).
class RenderStableSlot extends RenderProxyBox {
  @override
  Rect get semanticBounds =>
      Offset.zero & Size(math.max(size.width, 1), math.max(size.height, 1));

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..explicitChildNodes = true;
  }
}
