// SPDX-License-Identifier: MPL-2.0
//
// DSN-083: pulled down past its top, a page shows no empty strip over its
// hero: the picture grows up into it from its lower edge, so its own colours
// go on to the edge of the window and let go together with the page.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Stretches [child], the picture at the top of a page, over the room that an
/// overscroll opens above it. Outside a page, and where pages do not go past
/// their ends, it does nothing.
class HeroStretch extends SingleChildRenderObjectWidget {
  const HeroStretch({super.key, required super.child});

  static ScrollPosition? _page(BuildContext context) =>
      Scrollable.maybeOf(context, axis: Axis.vertical)?.position;

  @override
  RenderHeroStretch createRenderObject(BuildContext context) =>
      RenderHeroStretch(_page(context));

  @override
  void updateRenderObject(
    BuildContext context,
    RenderHeroStretch renderObject,
  ) => renderObject.page = _page(context);
}

/// Paints only: the layout of the page stays, nothing is built per frame.
class RenderHeroStretch extends RenderProxyBox {
  RenderHeroStretch(this._page);

  ScrollPosition? _page;
  set page(ScrollPosition? value) {
    if (value == _page) return;
    if (attached) _page?.removeListener(_moved);
    _page = value;
    if (attached) _page?.addListener(_moved);
    _moved();
  }

  double _over = 0;

  void _moved() {
    final p = _page;
    final over = p != null && p.hasPixels && p.hasContentDimensions
        ? math.max(0.0, p.minScrollExtent - p.pixels)
        : 0.0;
    if (over == _over) return;
    _over = over;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _page?.addListener(_moved);
  }

  @override
  void detach() {
    _page?.removeListener(_moved);
    super.detach();
  }

  Matrix4? get _transform {
    if (_over == 0 || size.height <= 0) return null;
    final scale = (size.height + _over) / size.height;
    return Matrix4.identity()
      ..translateByDouble(size.width / 2, size.height, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-size.width / 2, -size.height, 0, 1);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_transform case final m?) transform.multiply(m);
    super.applyPaintTransform(child, transform);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _transform,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );

  @override
  void paint(PaintingContext context, Offset offset) {
    final m = _transform;
    if (m == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      m,
      super.paint,
      oldLayer: layer is TransformLayer ? layer! as TransformLayer : null,
    );
  }
}
