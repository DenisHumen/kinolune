// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';

/// A list whose rows melt at an edge that has more behind it (DSN-054) and
/// stand whole at an edge that has nothing: the start of a list is never
/// dimmed, and a cut row never looks like the last one.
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

  bool _look(ScrollMetrics m, int depth) {
    if (depth != 0 || m.axis != Axis.vertical) return false;
    double part(double hidden) => (hidden / widget.extent).clamp(0.0, 1.0);
    final above = part(m.extentBefore), below = part(m.extentAfter);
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
            child: widget.child,
          ),
        ),
      );
}
