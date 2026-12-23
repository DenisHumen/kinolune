// SPDX-License-Identifier: MPL-2.0
//
// Dispersed light (DSN-053): the ring round the one main round action and
// the spectral line round a focused or chosen element. The colours are what
// glass does to white light, not a palette: blue, white, amber, always in
// this order from the outside in.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/widgets.dart';

import 'motion.dart';
import 'tokens.g.dart';

/// Colours of white light spread by an edge of glass.
abstract final class PaSpectrum {
  /// The outer side.
  static const blue = PaTokens.spectralOuter;

  /// The middle.
  static const white = PaTokens.spectralCore;

  /// The inner side.
  static const amber = PaTokens.spectralInner;
}

/// The ring shader, loaded once.
abstract final class PaSpectralShader {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// Loads the shader; safe to call more than once.
  static Future<void> preload() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(
          'packages/pa_design/shaders/spectral_ring.frag');
    } on Object catch (e) {
      debugPrint('spectral ring: shader not loaded ($e); drawn plainly');
    }
  }
}

/// The ring of dispersed light round [child] (a round icon). It turns a
/// little when it appears and while [active] (pointer, focus, touch), then
/// rests: nothing repaints while nobody looks at it. With [progress] it is
/// also how far the film was watched.
class PaSpectralRing extends StatefulWidget {
  /// A ring of the size of its box.
  const PaSpectralRing({
    super.key,
    this.progress,
    this.active = false,
    this.width = 1.6,
    this.inset = 3,
    this.strength = 1,
    this.greet = false,
    this.child,
  });

  /// Turn once when it appears: for a button that stays on its page, not
  /// for controls that come and go.
  final bool greet;

  /// 0..1 of the film; null: only light.
  final double? progress;

  /// Pointer over it, focus on it, a finger on it.
  final bool active;

  /// Width of the light, logical px.
  final double width;

  /// From the edge of the box to the middle of the ring.
  final double inset;

  /// Brightness.
  final double strength;

  /// The icon.
  final Widget? child;

  @override
  State<PaSpectralRing> createState() => _PaSpectralRingState();
}

class _PaSpectralRingState extends State<PaSpectralRing>
    with SingleTickerProviderStateMixin {
  static const _rest = -2.2;

  /// Turns per second while active.
  static const _speed = .09;

  /// The turn after appearing, seconds.
  static const _settle = 2.4;

  final _turn = ValueNotifier<double>(_rest);
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  double _left = 0;
  bool _still = false;

  void _tick(Duration now) {
    final dt = (now - _last).inMicroseconds / 1e6;
    _last = now;
    _left -= dt;
    if (_left <= 0) {
      _ticker.stop();
      return;
    }
    // Slows down over the last second and comes to rest.
    final ease = _left >= 1 ? 1.0 : _left * _left * (3 - 2 * _left);
    _turn.value += dt * _speed * 2 * math.pi * ease;
  }

  void _run(double seconds) {
    if (_still) return;
    _left = math.max(_left, seconds);
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = PaMotion.of(context).reduceMotion;
    if (still) {
      _ticker.stop();
      _turn.value = _rest;
    }
    final first = _still != still || _last == Duration.zero;
    _still = still;
    if (first && widget.greet) _run(_settle);
    if (PaSpectralShader._program == null) {
      PaSpectralShader.preload().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didUpdateWidget(PaSpectralRing old) {
    super.didUpdateWidget(old);
    // Six seconds of light on every touch or focus, then rest.
    if (widget.active && !old.active) _run(6);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          foregroundPainter: _RingPainter(
            turn: _turn,
            progress: widget.progress,
            width: widget.active ? widget.width * 1.25 : widget.width,
            inset: widget.inset,
            strength: widget.strength,
            program: PaSpectralShader._program,
          ),
          child: widget.child,
        ),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.turn,
    required this.progress,
    required this.width,
    required this.inset,
    required this.strength,
    required this.program,
  }) : super(repaint: turn);

  final ValueNotifier<double> turn;
  final double? progress;
  final double width;
  final double inset;
  final double strength;
  final ui.FragmentProgram? program;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2 - inset;
    if (radius <= 0) return;
    final program = this.program;
    if (program != null) {
      final s = program.fragmentShader()
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, radius)
        ..setFloat(3, width)
        ..setFloat(4, turn.value)
        ..setFloat(5, progress?.clamp(0.0, 1.0) ?? -1)
        ..setFloat(6, strength);
      canvas.drawRect(
          Offset.zero & size,
          Paint()
            ..shader = s
            ..blendMode = BlendMode.plus);
      return;
    }
    // Without the shader: three fine strokes.
    final centre = size.center(Offset.zero);
    final sweep = 2 * math.pi * (progress?.clamp(0.0, 1.0) ?? 1);
    for (final (color, by) in const [
      (PaSpectrum.blue, .8),
      (PaSpectrum.white, 0.0),
      (PaSpectrum.amber, -.8),
    ]) {
      final box = Rect.fromCircle(center: centre, radius: radius + by * width);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width * .9;
      canvas
        ..drawArc(box, 0, 2 * math.pi, false,
            paint..color = color.withValues(alpha: .18 * strength))
        ..drawArc(box, -math.pi / 2, sweep, false,
            paint..color = color.withValues(alpha: .7 * strength));
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress ||
      old.width != width ||
      old.inset != inset ||
      old.strength != strength ||
      old.program != program;
}

/// The spectral line round an element in focus or chosen: a white core
/// that reads on any picture, blue outside, amber inside, stronger towards
/// the light. Plain strokes: no shader, no blur, fit for a weak TV.
class PaSpectralBorder extends CustomPainter {
  /// A line round a box with corners of [radius].
  const PaSpectralBorder({
    required this.radius,
    this.opacity = 1,
    this.width = 1.5,
    this.gap = 0,
    this.quiet = false,
  });

  /// Corner radius of the element.
  final double radius;

  /// 0: nothing is drawn.
  final double opacity;

  /// Width of the white core.
  final double width;

  /// Space between the element and the line.
  final double gap;

  /// Chosen, not focused: a faint hairline instead of the full line.
  final bool quiet;

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final box = Offset.zero & size;
    void line(Color color, double out, double w, double least) {
      final r = box.inflate(gap + width / 2 + out);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            r, Radius.circular(math.max(radius + gap + width / 2 + out, 0))),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..shader = LinearGradient(
            begin: const Alignment(-.8, -1),
            end: const Alignment(.8, 1),
            colors: [
              color.withValues(alpha: opacity),
              color.withValues(alpha: opacity * least),
              color.withValues(alpha: opacity * least),
              color.withValues(alpha: opacity * .9),
            ],
            stops: const [0, .38, .62, 1],
          ).createShader(r),
      );
    }

    final low = quiet ? .22 : .0;
    // Under the core and wider than it: one line with coloured sides, not
    // three lines.
    line(PaSpectrum.blue, width * .55, width * 1.3, low);
    line(PaSpectrum.amber, -width * .55, width * 1.3, low);
    line(PaSpectrum.white, 0, width, quiet ? .22 : .82);
  }

  @override
  bool shouldRepaint(PaSpectralBorder old) =>
      old.radius != radius ||
      old.opacity != opacity ||
      old.width != width ||
      old.gap != gap ||
      old.quiet != quiet;
}
