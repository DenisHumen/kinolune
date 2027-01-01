// SPDX-License-Identifier: MPL-2.0
//
// The movements of the liquid bars (DSN-053): the lens under the chosen tab
// goes over like a drop — its front edge leaves first, the back edge
// catches up — and the bar steps back while the page is scrolled down.
// Everything is a spring, so a new target takes over from wherever the
// movement is, with its speed.

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, RenderProxyBox, ScrollDirection;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

/// A stretch from [left] to [right] whose edges are springs of their own.
class LiquidSpan extends ChangeNotifier {
  LiquidSpan(TickerProvider vsync)
    : _l = AnimationController.unbounded(vsync: vsync),
      _r = AnimationController.unbounded(vsync: vsync) {
    _l.addListener(notifyListeners);
    _r.addListener(notifyListeners);
  }

  final AnimationController _l, _r;
  double? _toLeft, _toRight;

  static final _front = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 520,
    ratio: .86,
  );
  static final _back = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 260,
    ratio: .9,
  );

  double get left => _l.value;
  double get right => _r.value;

  /// It is between two places.
  bool get moving => _l.isAnimating || _r.isAnimating;

  /// Goes to [left]..[right]; the first time, or with [still], at once.
  void go(double left, double right, {bool still = false}) {
    if (left == _toLeft && right == _toRight) return;
    final first = _toLeft == null;
    _toLeft = left;
    _toRight = right;
    if (first || still) {
      _l.value = left;
      _r.value = right;
      return;
    }
    final forward = left > _l.value;
    _l.animateWith(
      SpringSimulation(forward ? _back : _front, _l.value, left, _l.velocity),
    );
    _r.animateWith(
      SpringSimulation(forward ? _front : _back, _r.value, right, _r.velocity),
    );
  }

  @override
  void dispose() {
    _l.dispose();
    _r.dispose();
    super.dispose();
  }
}

/// 0..1 on a spring, a little past the ends on the way.
class LiquidStep extends ChangeNotifier {
  LiquidStep(TickerProvider vsync, {double value = 0})
    : _c = AnimationController.unbounded(vsync: vsync, value: value),
      _to = value {
    _c.addListener(notifyListeners);
  }

  final AnimationController _c;
  double _to;

  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 210,
    ratio: .84,
  );

  double get value => _c.value;

  void go(double to, {bool still = false}) {
    if (to == _to) return;
    _to = to;
    if (still) {
      _c.value = to;
      return;
    }
    _c.animateWith(SpringSimulation(_spring, _c.value, to, _c.velocity));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }
}

/// One place of a bar that steps back: [child] at [opacity]. Nearly gone it
/// is out of the way of fingers and of the mouse, and of nothing else: a
/// screen reader still reads and presses it, the keyboard still reaches it.
class BarPlace extends StatelessWidget {
  const BarPlace({super.key, required this.opacity, required this.child});

  final double opacity;
  final Widget child;

  @override
  Widget build(BuildContext context) => _Untouchable(
    on: opacity < .3,
    child: Opacity(
      opacity: opacity,
      alwaysIncludeSemantics: true,
      child: child,
    ),
  );
}

/// [IgnorePointer] takes the actions of a screen reader away too.
class _Untouchable extends SingleChildRenderObjectWidget {
  const _Untouchable({required this.on, required super.child});

  final bool on;

  @override
  _RenderUntouchable createRenderObject(BuildContext context) =>
      _RenderUntouchable(on);

  @override
  void updateRenderObject(BuildContext context, _RenderUntouchable r) =>
      r.on = on;
}

class _RenderUntouchable extends RenderProxyBox {
  _RenderUntouchable(this.on);

  bool on;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !on && super.hitTest(result, position: position);
}

/// Watches the page under the bars: they step back after a short way down
/// and return as soon as the page goes up, or at its top.
class BarsStepBack extends StatefulWidget {
  const BarsStepBack({
    super.key,
    required this.back,
    required this.scrolled,
    required this.child,
  });

  /// True while the bars are stepped back.
  final ValueNotifier<bool> back;

  /// True while the page is not at its top: something runs under the bars.
  final ValueNotifier<bool> scrolled;
  final Widget child;

  /// From here on the page counts as scrolled.
  static const scrolledFrom = 20.0;

  /// This far from the top the bars stay whole.
  static const _keep = 72.0;

  /// The way in one direction before they change.
  static const _way = 28.0;

  @override
  State<BarsStepBack> createState() => _BarsStepBackState();
}

class _BarsStepBackState extends State<BarsStepBack> {
  double _way = 0;

  /// Where the page was scrolled last.
  BuildContext? _page;

  /// A screen reader is on: it reads every section, so none of them is out
  /// of sight and the bars stay whole.
  bool _whole = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _whole = MediaQuery.accessibleNavigationOf(context);
    if (_whole && widget.back.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _whole) _set(false);
      });
    }
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is UserScrollNotification && n.direction == ScrollDirection.idle) {
      _way = 0;
    }
    if (n is! ScrollUpdateNotification) return false;
    _page = n.context;
    widget.scrolled.value = n.metrics.pixels > BarsStepBack.scrolledFrom;
    final by = n.scrollDelta ?? 0;
    if (n.metrics.pixels < BarsStepBack._keep) {
      _way = 0;
      _set(false);
      return false;
    }
    // The bounce at the end of a list is not a wish to go up.
    if (n.metrics.outOfRange) return false;
    if (by.sign != _way.sign) _way = 0;
    _way += by;
    if (_way > BarsStepBack._way) _set(true);
    if (_way < -BarsStepBack._way) _set(false);
    return false;
  }

  void _set(bool back) {
    final v = back && !_whole;
    if (widget.back.value != v) widget.back.value = v;
  }

  /// What is on the page became too short to scroll (another tab of it):
  /// nobody scrolls back, yet it stands at its top. Only the page that was
  /// scrolled: one that opens over it is laid out with nothing in it first.
  bool _onMetrics(ScrollMetricsNotification n) {
    final m = n.metrics;
    if (!identical(n.context, _page) ||
        m.axis != Axis.vertical ||
        m.maxScrollExtent > BarsStepBack.scrolledFrom ||
        !TickerMode.getValuesNotifier(n.context).value.enabled) {
      return false;
    }
    _way = 0;
    widget.scrolled.value = false;
    _set(false);
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: _onMetrics,
          child: widget.child,
        ),
      );
}

/// Reduce Motion for the liquid bars.
bool liquidStill(BuildContext context) => PaMotion.of(context).reduceMotion;
