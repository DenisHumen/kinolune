// SPDX-License-Identifier: MPL-2.0
//
// Something is being read (DSN-054, DSN-021): quiet shapes of what will stand
// there, in its places, breathing slowly. They come only when the wait is
// long enough to be seen, so a fast answer never flashes; with «Reduce
// motion» they stand still, and after a few breaths they rest: a TV that
// waits for a server all night draws nothing (DSN-074).

import 'package:flutter/widgets.dart';

import 'motion.dart';

/// [child] while something is on its way; screen readers hear [label].
class PaWaiting extends StatefulWidget {
  /// Shows [child] breathing.
  const PaWaiting({super.key, this.label, required this.child});

  /// Nothing is drawn this long.
  static const delay = Duration(milliseconds: 200);

  /// How long they breathe; then they stand still until the answer comes.
  static const breathes = Duration(milliseconds: 1300 * 2 * _breaths);

  static const _breaths = 4;

  /// What screen readers hear, once, when the wait is long enough to be seen;
  /// null for a part of a page that can be read already, and for the second
  /// of two on one page.
  final String? label;

  /// The shapes; screen readers do not meet them.
  final Widget child;

  @override
  State<PaWaiting> createState() => _PaWaitingState();
}

class _PaWaitingState extends State<PaWaiting> with TickerProviderStateMixin {
  late final _come = AnimationController(
    vsync: this,
    duration: PaWaiting.delay * 2.5,
    // «Reduce motion» of the system makes animations twenty times shorter:
    // the shapes would flash on every page.
    animationBehavior: AnimationBehavior.preserve,
  )..addListener(_seen);
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  late final _in = CurvedAnimation(
    parent: _come,
    curve: const Interval(.4, 1, curve: Curves.easeOut),
  );
  late final _out = CurvedAnimation(parent: _breath, curve: Curves.easeInOut);
  late final _dim = Tween<double>(begin: 1, end: .5).animate(_out);

  bool _said = false;
  bool _rests = false;

  void _seen() {
    if (!_said && _in.value > 0) setState(() => _said = true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_come.isDismissed) _come.forward();
    if (PaMotion.of(context).reduceMotion) {
      _breath
        ..stop()
        ..value = 0;
    } else if (!_rests && !_breath.isAnimating) {
      _breath
          .repeat(reverse: true, count: 2 * PaWaiting._breaths)
          .whenComplete(() => _rests = true);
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
  Widget build(BuildContext context) {
    final shapes = FadeTransition(
      opacity: _in,
      child: FadeTransition(
        opacity: _dim,
        child: ExcludeSemantics(child: widget.child),
      ),
    );
    final label = widget.label;
    if (label == null) return shapes;
    return Semantics(
      liveRegion: true,
      // Not said for a wait nobody sees.
      label: _said ? label : null,
      child: shapes,
    );
  }
}
