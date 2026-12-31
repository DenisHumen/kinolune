// SPDX-License-Identifier: MPL-2.0
//
// A small window over a page in glass and light (DSN-054): a title, words or
// a field, and the actions as capsules, at most one of them white. The glass
// and the blur of the page behind come from [showKDialog]; this is only what
// stands on it, instead of the Material AlertDialog with its text buttons.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';
import 'focusable.dart' show KButton;
import 'settings_tiles.dart' show settingsLeadStyle;

///
/// On a TV (docs/design/tv-mode.md 10.12) the remote starts at the way out,
/// also when an action that cannot be undone asks for the focus.
class KWindow extends StatefulWidget {
  const KWindow({
    super.key,
    required this.title,
    this.message,
    this.child,
    required this.actions,
    this.maxWidth = 440,
  });

  final String title;
  final String? message;

  /// A field or a list under the words.
  final Widget? child;

  /// [KButton]s, the way out first, the main one last. Side by side at the
  /// end of a wide window; on a phone in the hand they share its width
  /// (DSN-054). Where they do not fit beside each other they stand one under
  /// the other, the main one on top.
  final List<Widget> actions;
  final double maxWidth;

  @override
  State<KWindow> createState() => _KWindowState();
}

class _KWindowState extends State<KWindow> {
  final _wayOut = FocusNode(
    debugLabel: 'window-way-out',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startSafe());
  }

  void _startSafe() {
    if (!mounted || !KDensity.of(context).isTv) return;
    final buttons = widget.actions.whereType<KButton>();
    // A field takes the focus itself, and so does the button that asks for
    // it («Повторить»): its autofocus is not applied yet, so it is not in
    // the scope to be seen.
    if (!buttons.any((b) => b.destructive) &&
        (widget.child != null || buttons.any((b) => b.autofocus))) {
      return;
    }
    _wayOut.traversalDescendants.firstOrNull?.requestFocus();
  }

  @override
  void dispose() {
    _wayOut.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final KWindow(:title, :message, :child, :maxWidth) = widget;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    // The sizes of the specification are in pixels of 1920×1080, two a point.
    final pad = d.isTv ? 24.0 : (d.isCompact(context) ? 22.0 : 28.0);
    final actions = [
      for (final (i, a) in widget.actions.indexed)
        i == 0 ? Focus(focusNode: _wayOut, child: a) : a,
    ];
    return Dialog(
      insetPadding: EdgeInsets.all(d.isTv ? 40 : 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: d.isTv && child != null
              ? math.max(maxWidth, 540)
              : maxWidth,
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: title,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: d.isTv
                        ? theme.headlineSmall?.copyWith(
                            fontSize: 24,
                            height: 56 / 48,
                            fontWeight: FontWeight.w600,
                          )
                        : theme.headlineSmall,
                  ),
                ),
                if (message case final m?) ...[
                  const SizedBox(height: 8),
                  Text(
                    m,
                    style: d.isTv
                        ? settingsLeadStyle(context)?.copyWith(
                            fontSize: 14.5,
                            height: 38 / 29,
                            // Read from a sofa.
                            color: KColors.textPrimary.withValues(alpha: .8),
                          )
                        : settingsLeadStyle(context),
                  ),
                ],
                if (child case final c?) ...[const SizedBox(height: 18), c],
                const SizedBox(height: 24),
                FocusTraversalGroup(
                  child: d.isCompact(context)
                      ? KActions(children: actions)
                      : OverflowBar(
                          alignment: MainAxisAlignment.end,
                          spacing: d.isTv ? 20 : 12,
                          overflowAlignment: OverflowBarAlignment.end,
                          overflowDirection: VerticalDirection.up,
                          overflowSpacing: 10,
                          children: actions,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The actions of a window on a phone: equal parts of one row while each
/// has room for its words, otherwise one under the other, the last (main)
/// one on top. Measured by the words themselves, so a long language or a
/// large text size decides by itself.
class KActions extends MultiChildRenderObjectWidget {
  const KActions({super.key, this.gap = 10, required super.children});

  final double gap;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderActions(gap);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderActions).gap = gap;
}

class _ActionPlace extends ContainerBoxParentData<RenderBox> {}

class _RenderActions extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ActionPlace>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ActionPlace> {
  _RenderActions(this._gap);

  double _gap;
  set gap(double v) {
    if (v == _gap) return;
    _gap = v;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ActionPlace) child.parentData = _ActionPlace();
  }

  Size _place(
    BoxConstraints c,
    Size Function(RenderBox, BoxConstraints) size,
    void Function(RenderBox, Offset)? put,
  ) {
    final all = getChildrenAsList();
    if (all.isEmpty) return c.smallest;
    final width = c.maxWidth;
    final part = (width - _gap * (all.length - 1)) / all.length;
    final row = all.every(
      (b) => b.getMaxIntrinsicWidth(double.infinity) <= part,
    );
    if (row) {
      final sizes = [
        for (final b in all) size(b, BoxConstraints.tightFor(width: part)),
      ];
      final h = sizes.fold<double>(0, (m, s) => math.max(m, s.height));
      if (put != null) {
        for (final (i, b) in all.indexed) {
          put(b, Offset(i * (part + _gap), (h - sizes[i].height) / 2));
        }
      }
      return c.constrain(Size(width, h));
    }
    var y = 0.0;
    for (final b in all.reversed) {
      final s = size(b, BoxConstraints.tightFor(width: width));
      put?.call(b, Offset(0, y));
      y += s.height + _gap;
    }
    return c.constrain(Size(width, y - _gap));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _place(constraints, (b, c) => b.getDryLayout(c), null);

  @override
  void performLayout() => size = _place(constraints, (b, c) {
    b.layout(c, parentUsesSize: true);
    return b.size;
  }, (b, at) => (b.parentData! as _ActionPlace).offset = at);

  @override
  double computeMinIntrinsicWidth(double height) => getChildrenAsList().fold(
    0,
    (m, b) => math.max(m, b.getMinIntrinsicWidth(height)),
  );

  @override
  double computeMaxIntrinsicWidth(double height) {
    // Equal parts of one row.
    final all = getChildrenAsList();
    final part = all.fold<double>(
      0,
      (m, b) => math.max(m, b.getMaxIntrinsicWidth(height)),
    );
    return part * all.length + _gap * math.max(0, all.length - 1);
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
