// SPDX-License-Identifier: MPL-2.0
//
// A horizontal row of PaCards (DSN-026): it owns the PaCardGroup that greys
// the other cards out while one shows its preview, and paints the lifted
// card last so its scale overlaps the neighbours (palette-v2: «по краям
// немного перекрывает соседние карточки»). Hit testing follows the paint
// order: the lifted card is on top for the pointer too.
//
// The row scrolls horizontally and does not clip by default, so the lifted
// card and its shadow are not cut at the row's edges. Children are built
// eagerly: a lazy shelf for very long rows is part of DSN-020.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'card.dart';
import 'tokens.g.dart';

/// A horizontally scrolling row of [PaCard]s that greys the others out while
/// one shows its preview and raises the lifted one over its neighbours.
class PaCardRow extends StatefulWidget {
  /// A row of [children] (usually [PaCard]s).
  const PaCardRow({
    super.key,
    required this.children,
    this.gap = PaTokens.cardRowGap,
    this.padding = const EdgeInsets.all(PaTokens.cardRowGap),
    this.controller,
    this.clipBehavior = Clip.none,
    this.physics,
  });

  /// The cards, in reading order.
  final List<Widget> children;

  /// Space between cards (`card.row.gap`).
  final double gap;

  /// Room around the cards for the lift and its shadow.
  final EdgeInsetsGeometry padding;

  /// Scroll controller of the row.
  final ScrollController? controller;

  /// Clip of the scroll view; none by default (see the file comment).
  final Clip clipBehavior;

  /// Scroll physics.
  final ScrollPhysics? physics;

  @override
  State<PaCardRow> createState() => _PaCardRowState();
}

class _PaCardRowState extends State<PaCardRow> {
  final PaCardGroup _group = PaCardGroup();

  @override
  void dispose() {
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PaCardGroupScope(
      group: _group,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        controller: widget.controller,
        clipBehavior: widget.clipBehavior,
        physics: widget.physics,
        padding: widget.padding,
        child: FocusTraversalGroup(
          child: _RaisedRow(
            gap: widget.gap,
            group: _group,
            textDirection: Directionality.of(context),
            children: widget.children,
          ),
        ),
      ),
    );
  }
}

/// Lays children out side by side and paints the child that holds the
/// group's lifted card last.
class _RaisedRow extends MultiChildRenderObjectWidget {
  const _RaisedRow({
    required this.gap,
    required this.group,
    required this.textDirection,
    required super.children,
  });

  final double gap;
  final PaCardGroup group;
  final TextDirection textDirection;

  @override
  _RenderRaisedRow createRenderObject(BuildContext context) => _RenderRaisedRow(
        gap: gap,
        group: group,
        textDirection: textDirection,
      );

  @override
  void updateRenderObject(BuildContext context, _RenderRaisedRow r) {
    r
      ..gap = gap
      ..group = group
      ..textDirection = textDirection;
  }
}

class _RaisedRowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderRaisedRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _RaisedRowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _RaisedRowParentData> {
  _RenderRaisedRow({
    required double gap,
    required PaCardGroup group,
    required TextDirection textDirection,
  })  : _gap = gap,
        _group = group,
        _textDirection = textDirection;

  double _gap;
  set gap(double v) {
    if (v == _gap) return;
    _gap = v;
    markNeedsLayout();
  }

  PaCardGroup _group;
  set group(PaCardGroup v) {
    if (identical(v, _group)) return;
    if (attached) {
      _group.removeListener(markNeedsPaint);
      v.addListener(markNeedsPaint);
    }
    _group = v;
    markNeedsPaint();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection v) {
    if (v == _textDirection) return;
    _textDirection = v;
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _group.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _group.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _RaisedRowParentData) {
      child.parentData = _RaisedRowParentData();
    }
  }

  @override
  void performLayout() {
    final inner = BoxConstraints(maxHeight: constraints.maxHeight);
    final sizes = <Size>[];
    var child = firstChild;
    while (child != null) {
      child.layout(inner, parentUsesSize: true);
      sizes.add(child.size);
      child = childAfter(child);
    }
    var width = 0.0;
    var height = 0.0;
    for (final s in sizes) {
      width += s.width;
      if (s.height > height) height = s.height;
    }
    if (sizes.length > 1) width += _gap * (sizes.length - 1);
    size = constraints.constrain(Size(width, height));

    var x = _textDirection == TextDirection.rtl ? size.width : 0.0;
    child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _RaisedRowParentData;
      if (_textDirection == TextDirection.rtl) {
        x -= child.size.width;
        pd.offset = Offset(x, 0);
        x -= _gap;
      } else {
        pd.offset = Offset(x, 0);
        x += child.size.width + _gap;
      }
      child = childAfter(child);
    }
  }

  /// The child whose subtree holds the lifted card, or null.
  RenderBox? get _raised {
    final lifted = _group.lifted;
    if (lifted is! State || !lifted.mounted) return null;
    final card = lifted.context.findRenderObject();
    RenderObject? node = card;
    while (node != null && node.parent != this) {
      node = node.parent;
    }
    return node is RenderBox ? node : null;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final raised = _raised;
    var child = firstChild;
    while (child != null) {
      if (!identical(child, raised)) {
        final pd = child.parentData! as _RaisedRowParentData;
        context.paintChild(child, offset + pd.offset);
      }
      child = childAfter(child);
    }
    if (raised != null) {
      final pd = raised.parentData! as _RaisedRowParentData;
      context.paintChild(raised, offset + pd.offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    bool hit(RenderBox child) {
      final pd = child.parentData! as _RaisedRowParentData;
      return result.addWithPaintOffset(
        offset: pd.offset,
        position: position,
        hitTest: (result, transformed) =>
            child.hitTest(result, position: transformed),
      );
    }

    final raised = _raised;
    if (raised != null && hit(raised)) return true;
    var child = lastChild;
    while (child != null) {
      if (!identical(child, raised) && hit(child)) return true;
      child = childBefore(child);
    }
    return false;
  }

  @override
  double computeMinIntrinsicHeight(double width) => _maxChild(
        (c) => c.getMinIntrinsicHeight(double.infinity),
      );

  @override
  double computeMaxIntrinsicHeight(double width) => _maxChild(
        (c) => c.getMaxIntrinsicHeight(double.infinity),
      );

  double _maxChild(double Function(RenderBox) f) {
    var m = 0.0;
    var child = firstChild;
    while (child != null) {
      final v = f(child);
      if (v > m) m = v;
      child = childAfter(child);
    }
    return m;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = BoxConstraints(maxHeight: constraints.maxHeight);
    var width = 0.0;
    var height = 0.0;
    var n = 0;
    var child = firstChild;
    while (child != null) {
      final s = child.getDryLayout(inner);
      width += s.width;
      if (s.height > height) height = s.height;
      n++;
      child = childAfter(child);
    }
    if (n > 1) width += _gap * (n - 1);
    return constraints.constrain(Size(width, height));
  }
}
