// SPDX-License-Identifier: MPL-2.0
//
// A plain list with a raised lens under the chosen row (DSN-053): the lens
// slides to the next one like a drop, its front edge first. Monochrome,
// with one lit element; used where the chosen row opens something beside
// the list (Settings on a computer).

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaEdgeLight, PaSpectralEdge;

import '../shell/liquid_span.dart';
import '../theme/kinolune_theme.dart';

/// The body of a lens under a chosen item: a lighter spot of the surface it
/// lies on with the spectral edge round it. It has no backdrop of its own:
/// glass is not laid on glass. [lit]: the focus of the remote is on it.
class KLens extends StatelessWidget {
  const KLens({super.key, required this.radius, this.lit = false});

  final double radius;
  final bool lit;

  @override
  Widget build(BuildContext context) => PaSpectralEdge(
    radius: radius,
    light: PaEdgeLight.quiet,
    visible: !lit,
    child: AnimatedContainer(
      duration: KMotion.focusOut,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: lit
              ? [KColors.focusFill, KColors.focusFill, KColors.focusFill]
              : [
                  KColors.overlay(.16),
                  KColors.overlay(.08),
                  KColors.overlay(.12),
                ],
          stops: const [0, .62, 1],
        ),
      ),
      child: const SizedBox.expand(),
    ),
  );
}

class SlidingLens extends StatefulWidget {
  const SlidingLens({
    super.key,
    required this.children,
    required this.selected,
    required this.radius,
    this.gap = 2,
  });

  final List<Widget> children;

  /// Index of the chosen row; -1: none.
  final int selected;
  final double radius;
  final double gap;

  @override
  State<SlidingLens> createState() => _SlidingLensState();
}

class _SlidingLensState extends State<SlidingLens>
    with TickerProviderStateMixin {
  late final _span = LiquidSpan(this);
  final _box = GlobalKey();

  /// One for each row: a row keeps its state (the focus) when it is chosen.
  final _rows = <GlobalKey>[];
  bool _placed = false;

  void _measure() {
    if (!mounted) return;
    final box = _box.currentContext?.findRenderObject();
    if (widget.selected < 0 || widget.selected >= _rows.length) return;
    final row = _rows[widget.selected].currentContext?.findRenderObject();
    if (box is! RenderBox || row is! RenderBox || !row.hasSize) return;
    final top = row.localToGlobal(Offset.zero, ancestor: box).dy;
    _span.go(top, top + row.size.height, still: liquidStill(context));
    if (!_placed) setState(() => _placed = true);
  }

  @override
  void dispose() {
    _span.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    while (_rows.length < widget.children.length) {
      _rows.add(GlobalKey());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    return Stack(
      key: _box,
      children: [
        if (_placed && widget.selected >= 0)
          Positioned.fill(
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: _span,
                builder: (context, _) => Stack(
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: _span.left,
                      height: (_span.right - _span.left).clamp(
                        8.0,
                        double.infinity,
                      ),
                      child: KLens(radius: widget.radius),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, w) in widget.children.indexed)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : widget.gap),
                child: KeyedSubtree(key: _rows[i], child: w),
              ),
          ],
        ),
      ],
    );
  }
}
