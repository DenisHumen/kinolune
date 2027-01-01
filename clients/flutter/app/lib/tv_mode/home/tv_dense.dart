// SPDX-License-Identifier: MPL-2.0
//
// «Главная: больше полок» (DSN-073, docs/design/tv-mode.md 10.1): for a large
// library. No large picture; the posters of every shelf are such that two
// shelves are whole on the screen.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../theme/kinolune_theme.dart' show KDensity, KMotion;
import '../parts/tv_parts.dart';

/// Around the shelves of such a Home.
class TvDense extends InheritedWidget {
  const TvDense({super.key, required super.child});

  /// The width of a poster of a shelf here.
  static double posterWidth(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TvDense>() == null
      ? KDensity.of(context).posterWidth
      : posterHeight(MediaQuery.sizeOf(context).height) * 2 / 3;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TvDense>() != null;

  /// Under the bar; the row begins there.
  static final rowTop = tvPx(172);

  /// On a canvas [height] points high: 306, 264 and 213 of 1080, 939 and 831
  /// pixels (100, 115 and 130 %).
  static double posterHeight(double height) {
    final px = height * 2;
    final h = px >= 939
        ? 264 + (px - 939) * (306 - 264) / (1080 - 939)
        : 213 + (px - 831) * (264 - 213) / (939 - 831);
    return tvPx(math.min(306, math.max(180, h)));
  }

  @override
  bool updateShouldNotify(TvDense old) => false;
}

/// A card of such a shelf: [TvDenseCaption] in it knows of its focus.
class TvDenseCard extends StatelessWidget {
  const TvDenseCard({super.key, required this.child});

  final Widget child;

  static bool focused(BuildContext context) => Focus.of(context).hasFocus;

  @override
  Widget build(BuildContext context) => TvDense.of(context)
      ? Focus(
          canRequestFocus: false,
          skipTraversal: true,
          includeSemantics: false,
          child: child,
        )
      : child;
}

/// The name and the year stand under the card in the focus only, as large as
/// under the first row and longer than a poster is wide. The place under the
/// others is kept empty: no shelf moves.
class TvDenseCaption extends StatelessWidget {
  const TvDenseCaption({super.key, required this.name, required this.fact});

  final String name;
  final String fact;

  @override
  Widget build(BuildContext context) {
    final shown = TvDenseCard.focused(context);
    // The card is the button and has said both.
    return ExcludeSemantics(
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        // The words of two cards never lie over each other.
        duration: shown
            ? PaMotion.of(context).duration(KMotion.focus)
            : Duration.zero,
        child: _Inside(
          position: Scrollable.maybeOf(context)?.position,
          margin: KDensity.of(context).pageInsets.right,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                key: shown ? const ValueKey('tv-dense-name') : null,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: tvPx(38),
                  height: 46 / 38,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.2,
                  color: TvColours.text,
                ),
              ),
              Text(
                fact,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: tvPx(27),
                  height: 36 / 27,
                  color: TvColours.textSecond,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Wider than its card, from its left edge on; near the right edge of the
/// shelf it is pressed to the margin. The shelf scrolls under it, so where it
/// stands is found while it paints.
class _Inside extends SingleChildRenderObjectWidget {
  const _Inside({
    required this.position,
    required this.margin,
    required super.child,
  });

  final ScrollPosition? position;
  final double margin;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderInside(position, margin);

  @override
  void updateRenderObject(BuildContext context, _RenderInside render) => render
    ..position = position
    ..margin = margin;
}

class _RenderInside extends RenderProxyBox {
  _RenderInside(this._position, this._margin);

  static final _widest = tvPx(900);

  ScrollPosition? _position;
  set position(ScrollPosition? position) {
    if (identical(position, _position)) return;
    if (attached) _position?.removeListener(markNeedsPaint);
    _position = position;
    if (attached) _position?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  double _margin;
  set margin(double margin) {
    if (margin == _margin) return;
    _margin = margin;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _position?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _position?.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void performLayout() {
    child!.layout(BoxConstraints(maxWidth: _widest), parentUsesSize: true);
    size = constraints.constrain(child!.size);
  }

  double get _shift {
    final shelf = RenderAbstractViewport.maybeOf(this);
    if (shelf is! RenderBox) return 0;
    final box = shelf! as RenderBox;
    final x = localToGlobal(Offset.zero, ancestor: box).dx;
    final over = x + child!.size.width - (box.size.width - _margin);
    // Never past the left margin.
    return over <= 0 ? 0 : -math.min(over, math.max(0.0, x - _margin));
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.translateByDouble(_shift, 0, 0, 1);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      false;

  @override
  void paint(PaintingContext context, Offset offset) =>
      context.paintChild(child!, offset.translate(_shift, 0));
}
