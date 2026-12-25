// SPDX-License-Identifier: MPL-2.0
//
// Something is being read (DSN-054): quiet shapes of what will stand there,
// in its places, breathing slowly. They come only when the wait is long
// enough to be seen, so a fast answer never flashes; with «Reduce motion»
// they stand still.

import 'package:flutter/widgets.dart';

import 'motion.dart';

/// [child] while something is on its way; screen readers hear [label].
class PaWaiting extends StatefulWidget {
  /// Shows [child] breathing.
  const PaWaiting({super.key, required this.label, required this.child});

  /// What screen readers hear once the wait is long enough to be seen.
  final String label;

  /// The shapes; screen readers do not meet them.
  final Widget child;

  @override
  State<PaWaiting> createState() => _PaWaitingState();
}

class _PaWaitingState extends State<PaWaiting> with TickerProviderStateMixin {
  late final _come = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  );
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  /// Nothing for the first 200 ms.
  late final _in = CurvedAnimation(
    parent: _come,
    curve: const Interval(.4, 1, curve: Curves.easeOut),
  );
  late final _out = CurvedAnimation(parent: _breath, curve: Curves.easeInOut);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_come.isDismissed) _come.forward();
    if (PaMotion.of(context).reduceMotion) {
      _breath
        ..stop()
        ..value = 0;
    } else if (!_breath.isAnimating) {
      _breath.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _in.dispose();
    _out.dispose();
    _come.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Listenable.merge([_in, _out]),
        builder: (context, child) => Semantics(
          liveRegion: true,
          // Not said for a wait nobody sees.
          label: _in.value > 0 ? widget.label : null,
          child: Opacity(
            opacity: _in.value * (1 - .5 * _out.value),
            child: child,
          ),
        ),
        child: ExcludeSemantics(child: widget.child),
      );
}
