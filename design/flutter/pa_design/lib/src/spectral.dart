// SPDX-License-Identifier: MPL-2.0
//
// The light on optical glass (DSN-053). Dark glass is seen by its edge: a
// thin line of white light that gathers towards the light source and splits
// into its colours there (shaders/spectral_edge.frag).
//
// - [PaLightScope] knows where the light is: it leans to the pointer, to the
//   tilt of the device ([PaLight.tilt]) and otherwise comes from the upper
//   left, the same side as in the lens of PaGlass.
// - [PaSpectralEdge] draws the line round a control; [PaSpectralDecoration]
//   is the same line as a decoration, for the focus of any element.
// - [PaMoonRing] is the line round the one main round action; with a progress
//   it is the moon of the film: a crescent that grows to a full ring.
//
// The rim of a PaGlass or PaGlassDrops has the same line already, drawn by
// the lens shader: never lay a second one over it.
//
// Until the lens of the glass is there ([PaLiquidGlass.strength], UI-076) the
// line is a plain one and its light comes up together with the lens.
//
// Quieter versions of the same: Reduce Motion keeps the light where it is;
// without the shader, on a weak device, with «Reduce transparency» or high
// contrast, and on a light scheme, the line is a plain one.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'glass.dart';
import 'liquid_glass.dart' show PaLiquidGlass;
import 'motion.dart';
import 'tokens.g.dart';

/// The spectral edge shader, loaded once for the app.
abstract final class PaSpectral {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// Loads the shader; safe to call more than once.
  static Future<void> preload() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(
        'packages/pa_design/shaders/spectral_edge.frag',
      );
    } on Object catch (e) {
      debugPrint('spectral edge: shader not loaded ($e); a plain rim instead');
    }
  }

  /// Whether the edge can be drawn with its colours now.
  static bool get available => _program != null;

  /// For tests: forget the loaded shader.
  @visibleForTesting
  static void reset() {
    _program = null;
    _loading = null;
  }
}

/// Where the light of the scene is.
class PaLight extends ChangeNotifier {
  Offset? _pointer;
  Offset _tilt = Offset.zero;

  /// The light when nothing moves it: from the upper left.
  static const rest = Offset(-.62, -.78);

  /// How near the pointer has to be to pull the light to itself, px.
  static const double reach = 460;

  /// The pointer in the view; null: none (touch, a remote).
  Offset? get pointer => _pointer;

  /// The lean of the device from the platform's gravity sensor, each axis
  /// -1..1 (0: as it is usually held). The light slides the other way, as
  /// a reflection does.
  Offset get tilt => _tilt;
  set tilt(Offset v) {
    final next = Offset(v.dx.clamp(-1, 1), v.dy.clamp(-1, 1));
    if ((next - _tilt).distance < .01) return;
    _tilt = next;
    notifyListeners();
  }

  void _setPointer(Offset? v) {
    if (v == _pointer) return;
    _pointer = v;
    notifyListeners();
  }

  /// Towards the light from an element at [box] of the view, length 0..1.
  Offset towards(Rect box) {
    var d = rest - _tilt * .9;
    final p = _pointer;
    if (p != null && !box.isEmpty) {
      final v = p - box.center;
      // Inside the box the light is under the pointer; outside it stays on
      // the rim and fades to the resting place with the distance.
      final unit = Offset(v.dx / (box.width / 2), v.dy / (box.height / 2));
      final near = unit.distance > 1 ? unit / unit.distance : unit;
      final gap = Offset(
        math.max(v.dx.abs() - box.width / 2, 0),
        math.max(v.dy.abs() - box.height / 2, 0),
      ).distance;
      final k = (1 - gap / reach).clamp(0.0, 1.0);
      d = Offset.lerp(d, near, k * k * (3 - 2 * k))!;
    }
    return d.distance > 1 ? d / d.distance : d;
  }
}

/// Gives the subtree one [PaLight] and moves it with the mouse. The pointer
/// is eased, so the light glides after it and never jumps.
class PaLightScope extends StatefulWidget {
  /// A light for [child].
  const PaLightScope({super.key, required this.child});

  /// The app.
  final Widget child;

  /// The closest light, or null.
  static PaLight? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LightScope>()?.light;

  @override
  State<PaLightScope> createState() => _PaLightScopeState();
}

class _PaLightScopeState extends State<PaLightScope>
    with SingleTickerProviderStateMixin {
  final _light = PaLight();
  late final Ticker _ticker = createTicker(_tick);
  Offset? _target;
  Duration _last = Duration.zero;

  void _tick(Duration now) {
    final target = _target;
    final at = _light.pointer;
    if (target == null || at == null) return _ticker.stop();
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, .05);
    _last = now;
    // Critically damped follow, the same at any frame rate.
    final next = Offset.lerp(at, target, 1 - math.exp(-dt * 16))!;
    if ((next - target).distance < .5) {
      _light._setPointer(target);
      _ticker.stop();
    } else {
      _light._setPointer(next);
    }
  }

  void _move(Offset at) {
    if (PaMotion.of(context).reduceMotion) return _light._setPointer(null);
    _target = at;
    if (_light.pointer == null) _light._setPointer(at);
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _light.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerHover: (e) {
          if (e.kind == ui.PointerDeviceKind.mouse) _move(e.position);
        },
        child: _LightScope(light: _light, child: widget.child),
      );
}

class _LightScope extends InheritedWidget {
  const _LightScope({required this.light, required super.child});

  final PaLight light;

  @override
  bool updateShouldNotify(_LightScope old) => old.light != light;
}

/// How much light an edge gathers.
enum PaEdgeLight {
  /// A panel something brighter lies on (the lens of the navigation).
  faint,

  /// Controls at rest: a thread of light.
  quiet,

  /// The main lens, the control under the pointer.
  lit,

  /// The remote's or keyboard's focus: a full line, readable from the sofa.
  focus,
}

/// Draws the spectral edge over [child], along a rounded rim of [radius].
class PaSpectralEdge extends StatelessWidget {
  /// The edge of a control.
  const PaSpectralEdge({
    super.key,
    required this.radius,
    this.light = PaEdgeLight.quiet,
    this.gap = 0,
    this.visible = true,
    this.scale = 1,
    this.child,
  });

  /// Corner radius of the rim.
  final double radius;

  /// How strong it is.
  final PaEdgeLight light;

  /// Draws the line this far outside the child (the focus of a card).
  final double gap;

  /// Fades the edge in and out.
  final bool visible;

  /// Thickness of the line.
  final double scale;

  /// The control.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final edge = Positioned(
      left: -gap,
      top: -gap,
      right: -gap,
      bottom: -gap,
      child: IgnorePointer(
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: visible ? 1 : 0),
          duration: PaMotion.of(context).fast,
          builder: (context, t, _) => t <= 0
              ? const SizedBox.expand()
              : _Edge(radius: radius + gap, look: _Look.of(light, scale, t)),
        ),
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [if (child != null) child!, edge],
    );
  }
}

/// The ring of light round the one main round action of a screen.
///
/// Without [progress] the light rests on the ring as on any edge. With it
/// the ring is lit clockwise from the top as far as the film was watched, a
/// sliver at first, the full moon at the end. [busy] turns the lit arc round
/// (loading, buffering). While [active] (pointer, finger, focus) the ring is
/// brighter and its light goes round for a few seconds; [greet] does it once
/// when the ring appears. Then nothing repaints. Under Reduce Motion it
/// stands still.
class PaMoonRing extends StatefulWidget {
  /// A ring round [child].
  const PaMoonRing({
    super.key,
    this.progress,
    this.busy = false,
    this.active = false,
    this.greet = false,
    this.inset = 4,
    this.scale = 1,
    this.gain = 1,
    this.awake,
    this.child,
  });

  /// Watched share 0..1; null: a plain ring.
  final double? progress;

  /// Something is on its way. With Reduce Motion the whole ring breathes
  /// slowly instead of turning: an arc that stands still would read as a
  /// progress that has stopped.
  final bool busy;

  /// Pointer over it, focus on it, a finger on it.
  final bool active;

  /// The light goes round once when the ring appears: for a button that
  /// stays on its page, not for controls that come and go.
  final bool greet;

  /// The ring runs this far inside the edge of the lens.
  final double inset;

  /// Thickness of the ring.
  final double scale;

  /// Strength of its light.
  final double gain;

  /// On a TV: tells of every press of the remote. The ring then lives while
  /// it is [active]: half a turn at once ([PaRingPace.answer]), after it a
  /// slow one, and rest once nobody has pressed anything for a while. On a
  /// weak device it stands still.
  final Listenable? awake;

  /// The lens.
  final Widget? child;

  @override
  State<PaMoonRing> createState() => _PaMoonRingState();
}

/// How fast the light of a ring that lives goes round, in turns a second
/// (DSN-062, docs/design/tv-mode.md 6).
abstract final class PaRingPace {
  /// The slow walk: a turn in 16 seconds.
  static const walk = 1 / 16;

  /// The answer to the focus: about half a turn, in [answers] seconds.
  static const answers = .8;

  /// Seconds without a press before it comes to rest, and how long that takes.
  static const rests = 8.0, settles = 1.5;

  /// What the answer adds to the walk [since] seconds after the focus came.
  static double answer(double since) {
    if (since < 0 || since >= answers) return 0;
    final left = 1 - since / answers;
    // The area under it and the walk is half a turn.
    return 3 / answers * (.5 - walk * answers) * left * left;
  }

  /// The share of the walk [idle] seconds after the last press.
  static double calm(double idle) {
    final left = 1 - ((idle - rests) / settles).clamp(0.0, 1.0);
    return left * left * (3 - 2 * left);
  }
}

class _PaMoonRingState extends State<PaMoonRing>
    with SingleTickerProviderStateMixin {
  /// Seconds of light after appearing and after a touch or focus.
  static const _greeting = 2.4, _answer = 6.0;

  /// Turns per second: of the light, of the arc of [PaMoonRing.busy].
  static const _speed = .11, _busySpeed = .62;

  final _turn = ValueNotifier<double>(0);

  /// How much of the ring is there while it waits without turning.
  final _breath = ValueNotifier<double>(1);
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  double _left = 0;
  bool _still = false, _met = false, _weak = false;

  /// Seconds since the focus came and since the last press ([_lives]).
  double _since = double.infinity, _idle = double.infinity;

  bool get _lives => widget.awake != null && !widget.busy;

  /// A press, or the focus that has just come.
  void _wake({bool answer = false}) {
    if (!_lives || !widget.active || _still || _weak) return;
    _idle = 0;
    if (answer) _since = 0;
    if (_ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  void _pressed() => _wake();

  void _live(double dt) {
    _since += dt;
    _idle += dt;
    if (!widget.active || _idle >= PaRingPace.rests + PaRingPace.settles) {
      return _ticker.stop();
    }
    final v =
        PaRingPace.walk * PaRingPace.calm(_idle) + PaRingPace.answer(_since);
    _turn.value = (_turn.value + dt * v) % 1;
  }

  void _tick(Duration now) {
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, .1);
    _last = now;
    if (widget.busy) {
      if (_still) {
        _breath.value = .675 - .325 * math.cos(now.inMicroseconds / 1e6 * 2.4);
      } else {
        _turn.value = (_turn.value + dt * _busySpeed) % 1;
      }
      return;
    }
    if (_lives) return _live(dt);
    _left -= dt;
    if (_left <= 0) return _ticker.stop();
    // Slows down over the last second and comes to rest.
    final ease = _left >= 1 ? 1.0 : _left * _left * (3 - 2 * _left);
    _turn.value = (_turn.value + dt * _speed * ease) % 1;
  }

  void _run(double seconds) {
    if (_still && !widget.busy) return;
    _left = math.max(_left, seconds);
    if (_ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = PaMotion.of(context).reduceMotion;
    _weak = PaGlassSettings.maybeOf(context)?.performance ==
        PaPerformanceProfile.reduced;
    if (!_met) widget.awake?.addListener(_pressed);
    if (_weak && _lives) _ticker.stop();
    if (_still) {
      _ticker.stop();
      _turn.value = 0;
      if (widget.busy) _run(_greeting);
    } else if (widget.busy || (widget.greet && !_met)) {
      _run(_greeting);
    } else if (!_met) {
      // It may come with the focus on it.
      _wake(answer: true);
    }
    _met = true;
  }

  @override
  void didUpdateWidget(PaMoonRing old) {
    super.didUpdateWidget(old);
    if (old.awake != widget.awake) {
      old.awake?.removeListener(_pressed);
      widget.awake?.addListener(_pressed);
    }
    if (widget.active && !old.active) {
      _lives ? _wake(answer: true) : _run(_answer);
    }
    if (widget.busy && !old.busy) _run(_greeting);
    if (old.busy && !widget.busy) {
      _turn.value = 0;
      _breath.value = 1;
      if (_still) _ticker.stop();
      _wake();
    }
  }

  @override
  void dispose() {
    widget.awake?.removeListener(_pressed);
    _ticker.dispose();
    _turn.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p =
        widget.busy ? (_still ? null : .62) : widget.progress?.clamp(0.0, 1.0);
    final gain = widget.gain * (widget.active ? 1.2 : 1);
    Widget edge = _Edge(
      radius: 9999,
      turn: _turn,
      turnsArc: widget.busy && !_still,
      look: _Look(
        width: .95 * widget.scale,
        spread: 1.0 * widget.scale,
        gain: 1.1 * gain,
        base: .2 * gain,
        reach: 1.7,
        arc: p,
        inset: widget.inset,
      ),
    );
    if (widget.busy) {
      edge = Semantics(
        role: SemanticsRole.loadingSpinner,
        child: _still
            ? ListenableBuilder(
                listenable: _breath,
                builder: (context, child) =>
                    Opacity(opacity: _breath.value, child: child),
                child: edge,
              )
            : edge,
      );
    }
    return Stack(
      fit: StackFit.passthrough,
      alignment: Alignment.center,
      children: [
        if (widget.child != null) widget.child!,
        Positioned.fill(child: IgnorePointer(child: edge)),
      ],
    );
  }
}

/// The spectral edge as a decoration: it fades in and out with the
/// container that carries it. The focus of every element in the app
/// ([PaEdgeLight.focus]): a full line of white light [gap] px off the
/// element, readable from the sofa.
class PaSpectralDecoration extends Decoration {
  /// A line round a box with corners of [radius].
  const PaSpectralDecoration({
    required this.radius,
    this.light = PaEdgeLight.focus,
    this.opacity = 1,
    this.gap = 0,
    this.scale = 1,
    this.towards = PaLight.rest,
    this.quiet = false,
    this.dark = false,
  });

  /// Corner radius of the element.
  final double radius;

  /// How strong the line is.
  final PaEdgeLight light;

  /// 0: nothing is drawn.
  final double opacity;

  /// Space between the element and the line.
  final double gap;

  /// Thickness of the line.
  final double scale;

  /// Where the light comes from, length 0..1.
  final Offset towards;

  /// A plain line (see [quietOf]).
  final bool quiet;

  /// The line is dark: on a light page.
  final bool dark;

  /// Whether edges are drawn as plain lines in [context].
  static bool quietOf(BuildContext context) => _Edge._quiet(context);

  /// Whether they are dark there.
  static bool darkOf(BuildContext context) => _Edge._light(context);

  @override
  PaSpectralDecoration? lerpFrom(Decoration? a, double t) =>
      a is PaSpectralDecoration
          ? PaSpectralDecoration(
              radius: radius,
              // While it goes out it stays the line it was.
              light: opacity > 0 ? light : a.light,
              opacity: a.opacity + (opacity - a.opacity) * t,
              gap: opacity > 0 ? gap : a.gap,
              scale: scale,
              towards: Offset.lerp(a.towards, towards, t)!,
              quiet: quiet,
              dark: dark,
            )
          : null;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _SpectralBoxPainter(this, onChanged);

  @override
  bool operator ==(Object other) =>
      other is PaSpectralDecoration &&
      other.radius == radius &&
      other.light == light &&
      other.opacity == opacity &&
      other.gap == gap &&
      other.scale == scale &&
      other.towards == towards &&
      other.quiet == quiet &&
      other.dark == dark;

  @override
  int get hashCode =>
      Object.hash(radius, light, opacity, gap, scale, towards, quiet, dark);
}

class _SpectralBoxPainter extends BoxPainter {
  _SpectralBoxPainter(this.d, super.onChanged) {
    if (onChanged case final changed? when PaLiquidGlass.strength.value < 1) {
      PaLiquidGlass.strength.addListener(changed);
    }
  }

  final PaSpectralDecoration d;
  ui.FragmentShader? _shader;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    final t = d.opacity.clamp(0.0, 1.0);
    if (size == null || size.isEmpty || t <= 0) return;
    final box = (offset & size).inflate(d.gap);
    final radius =
        math.min(d.radius, math.min(size.width, size.height) / 2) + d.gap;
    final look = _Look.of(d.light, d.scale, t);
    final program = PaSpectral._program;
    final k = d.quiet || program == null ? 0.0 : _Look._light;
    if (k < 1) {
      _Look.plain(
        canvas,
        box,
        radius,
        look,
        0,
        d.dark ? _Edge.dark : PaTokens.spectralCore,
        1 - k,
      );
    }
    if (k > 0) {
      look._lit(k).paint(
            canvas,
            box,
            radius,
            _shader ??= program!.fragmentShader(),
            d.towards,
            0,
          );
    }
  }

  @override
  void dispose() {
    if (onChanged case final changed?) {
      PaLiquidGlass.strength.removeListener(changed);
    }
    _shader?.dispose();
    super.dispose();
  }
}

@immutable
class _Look {
  const _Look({
    required this.width,
    required this.spread,
    required this.gain,
    required this.base,
    required this.reach,
    this.arc,
    this.inset = .8,
  });

  final double width, spread, gain, base, reach, inset;
  final double? arc;

  /// The look of [light], [t] of it there.
  static _Look of(PaEdgeLight light, double scale, double t) => switch (light) {
        PaEdgeLight.faint => _Look(
            width: .5 * scale,
            spread: .35 * scale,
            gain: .3 * t,
            base: .09 * t,
            reach: 1.1,
          ),
        PaEdgeLight.quiet => _Look(
            width: .55 * scale,
            spread: .5 * scale,
            gain: .62 * t,
            base: .10 * t,
            reach: 1.5,
          ),
        PaEdgeLight.lit => _Look(
            width: .85 * scale,
            spread: .8 * scale,
            gain: 1.05 * t,
            base: .16 * t,
            reach: 1.35,
          ),
        PaEdgeLight.focus => _Look(
            width: 1.15 * scale,
            spread: .8 * scale,
            gain: .8 * t,
            base: .86 * t,
            reach: 1.6,
          ),
      };

  /// The line of light on the rim of [box].
  void paint(
    Canvas canvas,
    Rect box,
    double r,
    ui.FragmentShader shader,
    Offset light,
    double turn,
  ) {
    var i = 0;
    void f(double v) => shader.setFloat(i++, v);
    f(box.left);
    f(box.top);
    f(box.width);
    f(box.height);
    f(r);
    f(width);
    f(spread);
    f(light.dx);
    f(light.dy);
    f(gain);
    f(base);
    f(arc ?? -1);
    f(turn);
    f(inset);
    f(reach);
    // Only the band the line and its bloom can reach is shaded.
    final out = (width * 2 + spread) * 2.2;
    final band = inset + width * 9 + spread;
    final rr = RRect.fromRectAndRadius(box, Radius.circular(r));
    final paint = Paint()..shader = shader;
    if (band * 2 >= box.shortestSide) {
      canvas.drawRRect(rr.inflate(out), paint);
    } else {
      canvas.drawDRRect(rr.inflate(out), rr.deflate(band), paint);
    }
  }

  /// How much of the light is there, 0..1: it comes with the lens of the
  /// glass.
  static double get _light => PaLiquidGlass.strength.value.clamp(0.0, 1.0);

  /// The same with [k] of its light.
  _Look _lit(double k) => k == 1
      ? this
      : _Look(
          width: width,
          spread: spread,
          gain: gain * k,
          base: base * k,
          reach: reach,
          arc: arc,
          inset: inset,
        );

  /// The quiet edge: one even line, an arc of it for a progress. [k]: how
  /// much of it is left while the light comes up.
  static void plain(
    Canvas canvas,
    Rect box,
    double r,
    _Look look,
    double turn,
    Color plain,
    double k,
  ) {
    final strong = (look.base + look.gain * .16).clamp(0.0, 1.0) * k;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1, look.width * 2)
      ..color = plain.withValues(alpha: strong);
    final arc = look.arc;
    final inner = box.deflate(look.inset + paint.strokeWidth / 2 - .5);
    if (inner.isEmpty) return;
    if (arc == null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          inner,
          Radius.circular(math.max(r - look.inset, 0)),
        ),
        paint,
      );
      return;
    }
    canvas
      ..drawOval(inner, paint..color = plain.withValues(alpha: .2 * k))
      ..drawArc(
        inner,
        -math.pi / 2 + turn * 2 * math.pi,
        math.pi * 2 * arc,
        false,
        paint
          ..color = plain.withValues(alpha: .95 * k)
          ..strokeCap = StrokeCap.round,
      );
  }

  @override
  bool operator ==(Object other) =>
      other is _Look &&
      other.width == width &&
      other.spread == spread &&
      other.gain == gain &&
      other.base == base &&
      other.reach == reach &&
      other.inset == inset &&
      other.arc == arc;

  @override
  int get hashCode => Object.hash(width, spread, gain, base, reach, inset, arc);
}

class _Edge extends LeafRenderObjectWidget {
  const _Edge({
    required this.radius,
    required this.look,
    this.turn,
    this.turnsArc = false,
  });

  final double radius;
  final _Look look;

  /// Turns the light, or the lit arc with [turnsArc].
  final ValueNotifier<double>? turn;
  final bool turnsArc;

  static const dark = PaTokens.bgSunken;

  /// White light is not seen on a light page: there the line is dark.
  static bool _light(BuildContext context) =>
      PaGlassSettings.schemeOf(context).thick.fallback.computeLuminance() > .5;

  static Color _plain(BuildContext context) =>
      _light(context) ? dark : PaTokens.spectralCore;

  static bool _quiet(BuildContext context) =>
      _light(context) || PaGlassSettings.modeOf(context) == PaGlassMode.opaque;

  @override
  _RenderEdge createRenderObject(BuildContext context) => _RenderEdge(
        radius: radius,
        look: look,
        turn: turn,
        turnsArc: turnsArc,
        light: PaLightScope.maybeOf(context),
        plain: _plain(context),
        quiet: _quiet(context),
      );

  @override
  void updateRenderObject(BuildContext context, _RenderEdge r) => r
    ..radius = radius
    ..look = look
    ..turn = turn
    ..turnsArc = turnsArc
    ..light = PaLightScope.maybeOf(context)
    ..plain = _plain(context)
    ..quiet = _quiet(context);
}

/// Its own repaint boundary: when the light moves, only the line is drawn
/// again, not the lens under it.
class _RenderEdge extends RenderBox {
  _RenderEdge({
    required double radius,
    required _Look look,
    required ValueNotifier<double>? turn,
    required bool turnsArc,
    required PaLight? light,
    required Color plain,
    required bool quiet,
  })  : _radius = radius,
        _look = look,
        _turn = turn,
        _turnsArc = turnsArc,
        _light = light,
        _plain = plain,
        _quiet = quiet;

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  _Look _look;
  set look(_Look v) {
    if (v == _look) return;
    _look = v;
    markNeedsPaint();
  }

  Color _plain;
  set plain(Color v) {
    if (v == _plain) return;
    _plain = v;
    markNeedsPaint();
  }

  bool _quiet;
  set quiet(bool v) {
    if (v == _quiet) return;
    _quiet = v;
    markNeedsPaint();
  }

  bool _turnsArc;
  set turnsArc(bool v) {
    if (v == _turnsArc) return;
    _turnsArc = v;
    markNeedsPaint();
  }

  ValueNotifier<double>? _turn;
  set turn(ValueNotifier<double>? v) {
    if (v == _turn) return;
    if (attached) _turn?.removeListener(markNeedsPaint);
    _turn = v;
    if (attached) v?.addListener(markNeedsPaint);
  }

  PaLight? _light;
  set light(PaLight? v) {
    if (v == _light) return;
    if (attached) _light?.removeListener(_moved);
    _light = v;
    if (attached) v?.addListener(_moved);
    markNeedsPaint();
  }

  Offset _drawn = PaLight.rest;
  ui.FragmentShader? _shader;

  void _moved() {
    if (!hasSize || _quiet) return;
    if ((_towards() - _drawn).distance > .012) markNeedsPaint();
  }

  Offset _towards() =>
      _light?.towards(
        MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size),
      ) ??
      PaLight.rest;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _light?.addListener(_moved);
    _turn?.addListener(markNeedsPaint);
    PaLiquidGlass.strength.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _light?.removeListener(_moved);
    _turn?.removeListener(markNeedsPaint);
    PaLiquidGlass.strength.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    final box = offset & size;
    final r = math.min(_radius, size.shortestSide / 2);
    final program = PaSpectral._program;
    final turn = _turn?.value ?? 0;
    final k = _quiet || program == null ? 0.0 : _Look._light;
    if (k < 1) {
      _Look.plain(
        context.canvas,
        box,
        r,
        _look,
        _turnsArc ? turn : 0,
        _plain,
        1 - k,
      );
    }
    if (k <= 0) return;
    _drawn = _towards();
    var light = _drawn;
    if (!_turnsArc && turn != 0) {
      final a = turn * 2 * math.pi, c = math.cos(a), s = math.sin(a);
      light = Offset(light.dx * c - light.dy * s, light.dx * s + light.dy * c);
    }
    _look._lit(k).paint(
          context.canvas,
          box,
          r,
          _shader ??= program!.fragmentShader(),
          light,
          _turnsArc ? turn : 0,
        );
  }
}
