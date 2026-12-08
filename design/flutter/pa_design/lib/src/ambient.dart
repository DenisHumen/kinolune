// SPDX-License-Identifier: MPL-2.0
//
// Ambient light (DSN-012, docs/design/palette-v2.md «Требование 3»): two or
// three very soft radial spots of an accent (6–12 % opacity) behind content,
// like lamp light on a concrete wall; in the player and on a detail page the
// colour comes from the art (PaAccent.muted of the dominant colour). The
// spots drift slowly (one cycle in 45 s, a few per cent) — barely noticeable.
//
// Mode (PaAmbientLight.modeOf):
// * animated — drifting spots;
// * still — the same spots without drift: Reduce Motion (OS or app,
//   PaMotion) or a reduced performance profile (TV boxes, power saving);
// * off — nothing drawn: «Reduce transparency» or high contrast.
//
// Cost (DSN-030, the light sits behind every screen): the drift moves a few
// pixels a second, so it is redrawn at [PaAmbientLight.frameInterval]
// (10 fps) by a timer instead of every display frame, and the content above
// is a separate layer that is not repainted with the light.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'glass.dart';
import 'motion.dart';

/// How a [PaAmbientLight] is drawn.
enum PaAmbientMode {
  /// Soft spots that drift slowly.
  animated,

  /// The same spots, standing still.
  still,

  /// No ambient light.
  off,
}

/// Soft coloured light behind [child].
class PaAmbientLight extends StatefulWidget {
  /// Light of [colour] (and [secondary], if given) behind [child].
  const PaAmbientLight({
    super.key,
    required this.colour,
    this.secondary,
    this.intensity = 0.1,
    this.mode,
    this.child,
  }) : assert(intensity >= 0 && intensity <= 1);

  /// Main colour of the light (an accent or [PaAccent.muted] art colour).
  final Color colour;

  /// Second colour (palette-v2: `accent2`); [colour] if null.
  final Color? secondary;

  /// Peak opacity of a spot; palette-v2 asks 0.06–0.12.
  final double intensity;

  /// Forces a mode; null follows [modeOf].
  final PaAmbientMode? mode;

  /// Content over the light.
  final Widget? child;

  /// One drift cycle (palette-v2: 30–60 s).
  static const Duration period = Duration(seconds: 45);

  /// How far a spot drifts, as a share of the size.
  static const double drift = 0.04;

  /// How often a drifting light is redrawn.
  static const Duration frameInterval = Duration(milliseconds: 100);

  /// Global switch of the drift: false makes every light still (widget
  /// tests that wait for the screen to settle, screenshots).
  static bool driftEnabled = true;

  /// Global override of [modeOf] for every light without its own [mode]:
  /// app widget tests turn the light off (contrast audits sample the
  /// background), screenshots keep it still. Null in the app.
  static PaAmbientMode? forceMode;

  /// The mode in effect for [context]: off under «Reduce transparency» or
  /// high contrast, still under Reduce Motion or a reduced performance
  /// profile, animated otherwise.
  static PaAmbientMode modeOf(BuildContext context) {
    final mode = forceMode ?? _modeOf(context);
    return mode == PaAmbientMode.animated && !driftEnabled
        ? PaAmbientMode.still
        : mode;
  }

  static PaAmbientMode _modeOf(BuildContext context) {
    final glass = PaGlassSettings.maybeOf(context);
    if ((glass?.reduceTransparency ?? false) ||
        (MediaQuery.maybeHighContrastOf(context) ?? false)) {
      return PaAmbientMode.off;
    }
    if (PaMotion.of(context).reduceMotion ||
        glass?.performance == PaPerformanceProfile.reduced) {
      return PaAmbientMode.still;
    }
    return PaAmbientMode.animated;
  }

  @override
  State<PaAmbientLight> createState() => PaAmbientLightState();
}

/// State of a [PaAmbientLight]; [drifting] tells whether the light moves.
class PaAmbientLightState extends State<PaAmbientLight> {
  final ValueNotifier<double> _phase = ValueNotifier<double>(0);
  final Stopwatch _clock = Stopwatch();
  Timer? _tick;

  late PaAmbientMode _mode;

  /// Whether the light is drifting now.
  bool get drifting => _tick != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PaAmbientLight old) {
    super.didUpdateWidget(old);
    if (old.mode != widget.mode) _sync();
  }

  /// Runs the drift only in [PaAmbientMode.animated] and while tickers are
  /// on (not on a covered route or a hidden section).
  void _sync() {
    _mode = widget.mode ?? PaAmbientLight.modeOf(context);
    final run =
        _mode == PaAmbientMode.animated && TickerMode.valuesOf(context).enabled;
    if (run && _tick == null) {
      _clock.start();
      _tick = Timer.periodic(PaAmbientLight.frameInterval, (_) {
        final period = PaAmbientLight.period.inMicroseconds;
        _phase.value = (_clock.elapsedMicroseconds % period) / period;
      });
    } else if (!run && _tick != null) {
      _clock.stop();
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode;
    final child = widget.child ?? const SizedBox.expand();
    if (mode == PaAmbientMode.off) return child;
    return CustomPaint(
      painter: _AmbientPainter(
        colour: widget.colour,
        secondary: widget.secondary ?? widget.colour,
        intensity: widget.intensity,
        phase: mode == PaAmbientMode.animated ? _phase : null,
      ),
      // The content is not repainted with the light.
      child: RepaintBoundary(child: child),
    );
  }
}

class _AmbientPainter extends CustomPainter {
  _AmbientPainter({
    required this.colour,
    required this.secondary,
    required this.intensity,
    required this.phase,
  }) : super(repaint: phase);

  final Color colour;
  final Color secondary;
  final double intensity;

  /// 0…1 over one drift cycle; null — still.
  final ValueListenable<double>? phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0) return;
    final t = (phase?.value ?? 0) * 2 * math.pi;
    const d = PaAmbientLight.drift;
    final spots = <(Offset, double, Color, double)>[
      // centre (share of the size), radius (share of the longer side),
      // colour, opacity factor.
      (Offset(0.2 + d * math.sin(t), 0.25 + d * math.cos(t)), 0.65, colour, 1),
      (
        Offset(0.85 + d * math.cos(t), 0.8 + d * math.sin(t)),
        0.6,
        secondary,
        0.8
      ),
      (Offset(0.6 - d * math.sin(t), 0.1 + d * math.cos(t)), 0.45, colour, 0.6),
    ];
    final longer = size.longestSide;
    for (final (centre, radius, c, factor) in spots) {
      final o = Offset(centre.dx * size.width, centre.dy * size.height);
      final r = radius * longer;
      final a = (intensity * factor).clamp(0.0, 1.0);
      canvas.drawCircle(
        o,
        r,
        Paint()
          ..shader = RadialGradient(
            colors: <Color>[
              c.withValues(alpha: a),
              c.withValues(alpha: a * 0.4),
              c.withValues(alpha: 0),
            ],
            stops: const <double>[0, 0.45, 1],
          ).createShader(Rect.fromCircle(center: o, radius: r)),
      );
    }
  }

  @override
  bool shouldRepaint(_AmbientPainter old) =>
      old.colour != colour ||
      old.secondary != secondary ||
      old.intensity != intensity ||
      old.phase != phase;
}
