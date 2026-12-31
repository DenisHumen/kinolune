// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Room round a child that may turn out to be nothing (an offer without a
/// device to offer): no height, no room (BUG-456).
class PadUnlessEmpty extends SingleChildRenderObjectWidget {
  const PadUnlessEmpty({
    super.key,
    required this.padding,
    required super.child,
  });

  final EdgeInsets padding;

  @override
  RenderPadUnlessEmpty createRenderObject(BuildContext context) =>
      RenderPadUnlessEmpty(padding);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPadUnlessEmpty renderObject,
  ) => renderObject.padding = padding;
}

class RenderPadUnlessEmpty extends RenderShiftedBox {
  RenderPadUnlessEmpty(this._padding) : super(null);

  EdgeInsets _padding;
  set padding(EdgeInsets value) {
    if (value == _padding) return;
    _padding = value;
    markNeedsLayout();
  }

  Size _around(BoxConstraints constraints, Size inner) => constraints.constrain(
    inner.height == 0 ? Size(inner.width, 0) : _padding.inflateSize(inner),
  );

  @override
  Size computeDryLayout(BoxConstraints constraints) => _around(
    constraints,
    child?.getDryLayout(constraints.deflate(_padding)) ?? Size.zero,
  );

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.deflate(_padding), parentUsesSize: true);
    size = _around(constraints, child.size);
    (child.parentData! as BoxParentData).offset = child.size.height == 0
        ? Offset.zero
        : _padding.topLeft;
  }
}
