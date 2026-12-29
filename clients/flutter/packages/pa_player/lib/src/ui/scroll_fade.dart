// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/widgets.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

/// A list whose rows melt at an edge that has more behind it (DSN-054) and
/// stand whole at an edge that has nothing: the start of a list is never
/// dimmed, and a cut row never looks like the last one. The row under the
/// remote is kept clear of the melting edges.
class ScrollFade extends StatefulWidget {
  const ScrollFade({super.key, required this.child, this.extent = 40});

  /// Holds one vertical scrollable.
  final Widget child;

  /// How tall the melting edge is.
  final double extent;

  @override
  State<ScrollFade> createState() => _ScrollFadeState();
}

class _ScrollFadeState extends State<ScrollFade> {
  /// How much is hidden behind each edge: 0 nothing, 1 a whole [extent].
  double _above = 0, _below = 0;

  @visibleForTesting
  (double, double) get hidden => (_above, _below);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focused);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focused);
    super.dispose();
  }

  void _focused() {
    final node = FocusManager.instance.primaryFocus;
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional ||
        node?.context?.findAncestorStateOfType<_ScrollFadeState>() != this) {
      return;
    }
    // After the row itself has asked to be seen.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _clear(node!, 2))
      ..scheduleFrame();
  }

  void _clear(FocusNode node, int frames) {
    final context = node.context;
    if (!mounted || !node.hasPrimaryFocus || !(context?.mounted ?? false)) {
      return;
    }
    if (frames > 0) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) => _clear(node, frames - 1))
        ..scheduleFrame();
      return;
    }
    final position = Scrollable.maybeOf(
      context!,
      axis: Axis.vertical,
    )?.position;
    final row = context.findRenderObject();
    if (position == null ||
        position.isScrollingNotifier.value ||
        row == null ||
        !row.attached) {
      return;
    }
    final viewport = RenderAbstractViewport.maybeOf(row);
    if (viewport == null) return;
    // The offsets that put the row right inside of either edge.
    final first = viewport.getOffsetToReveal(row, 1).offset + widget.extent;
    final last = viewport.getOffsetToReveal(row, 0).offset - widget.extent;
    final at = position.pixels;
    final to = (first > last ? (first + last) / 2 : at.clamp(first, last))
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((to - at).abs() < 1) return;
    final time = PaMotion.of(
      this.context,
    ).duration(const Duration(milliseconds: 150));
    if (time == Duration.zero) {
      position.jumpTo(to);
    } else {
      position.animateTo(to, duration: time, curve: Curves.easeOut);
    }
  }

  bool _look(ScrollMetrics m, int depth) {
    if (depth != 0 || m.axis != Axis.vertical) return false;
    double part(double hidden) => (hidden / widget.extent).clamp(0.0, 1.0);
    // A list that grows upwards (a conversation) begins at the bottom.
    final up = m.axisDirection == AxisDirection.up;
    final above = part(up ? m.extentAfter : m.extentBefore);
    final below = part(up ? m.extentBefore : m.extentAfter);
    if (above != _above || below != _below) {
      setState(() {
        _above = above;
        _below = below;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _look(n.metrics, n.depth),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => _look(n.metrics, n.depth),
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) {
              final edge = r.height <= 0
                  ? 0.0
                  : (widget.extent / r.height).clamp(0.0, .5);
              Color left(double hidden) =>
                  Color.from(alpha: 1 - hidden, red: 1, green: 1, blue: 1);
              return LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [left(_above), left(0), left(0), left(_below)],
                stops: [0, edge, 1 - edge, 1],
              ).createShader(r);
            },
            // The mask ends between two pixels; the list ends before it.
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: widget.child,
            ),
          ),
        ),
      );
}
