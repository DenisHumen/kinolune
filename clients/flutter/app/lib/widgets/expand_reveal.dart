// SPDX-License-Identifier: MPL-2.0
//
// Smooth expand and collapse of a block (DSN-034): the height grows from
// the top while the content fades in, and the reverse on close. Durations
// and curves come from PaMotion, so «Reduce motion» (system or app) makes
// it instant. The child leaves the tree once collapsed (no hidden focus
// targets or semantics).

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

/// Shows [child] when [expanded], animating height and opacity.
class ExpandReveal extends StatefulWidget {
  const ExpandReveal({super.key, required this.expanded, required this.child});

  final bool expanded;
  final Widget child;

  @override
  State<ExpandReveal> createState() => _ExpandRevealState();
}

class _ExpandRevealState extends State<ExpandReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
  );
  late CurvedAnimation _size = _curve(Curves.easeInOut);
  late CurvedAnimation _fade = _curve(Curves.easeInOut);

  CurvedAnimation _curve(Curve c) => CurvedAnimation(parent: _c, curve: c);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final m = PaMotion.of(context);
    _c.duration = m.normal;
    _c.reverseDuration = m.fast;
    _size.dispose();
    _fade.dispose();
    _size = CurvedAnimation(
      parent: _c,
      curve: m.emphasized,
      reverseCurve: m.accelerate,
    );
    // The content shows once there is room for it and goes first on close.
    _fade = CurvedAnimation(
      parent: _c,
      curve: const Interval(0.25, 1, curve: Curves.easeOut),
      reverseCurve: const Interval(0.4, 1, curve: Curves.easeIn),
    );
  }

  @override
  void didUpdateWidget(ExpandReveal old) {
    super.didUpdateWidget(old);
    if (widget.expanded == old.expanded) return;
    if (_c.duration == Duration.zero) {
      _c.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _c.forward();
    } else {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _size.dispose();
    _fade.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) {
      if (_c.isDismissed) return const SizedBox.shrink();
      return ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: _size.value.clamp(0.0, 1.0),
          child: Opacity(opacity: _fade.value.clamp(0.0, 1.0), child: child),
        ),
      );
    },
    child: widget.child,
  );
}
