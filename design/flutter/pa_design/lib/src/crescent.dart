// SPDX-License-Identifier: MPL-2.0
//
// The crescent of clear dark glass with the play sign beside it (DSN-053,
// DSN-054): the mark of Kinolune as an object. Rare: the first run, an empty
// page that waits for the user, Kinolune+. The body is almost black; what is
// seen is the light that gathers in its hollow and along its rims and comes
// apart into colours there (shaders/crescent.frag).
//
// It is the lamp of a page that has no film yet: the light comes up on it
// once ([PaCrescent.rise]), leans to the pointer as on all glass
// ([PaLightScope]) and looks round while something is being looked for
// ([PaCrescent.seeking]). Then nothing repaints.
//
// Quieter versions of the same shape: under Reduce Motion the light is there
// at once and stands still; a weak device draws the same light once into a
// picture and shows that; without the shader the light is drawn with plain
// arcs; with «Reduce transparency», high contrast and on a light page it is a
// plain line.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'glass.dart';
import 'liquid_glass.dart' show PaLiquidGlass;
import 'motion.dart';
import 'spectral.dart';
import 'tokens.g.dart';

/// The shader of the crescent, loaded once for the app. Nothing waits for it:
/// a crescent that is already on screen takes it when it comes.
abstract final class PaCrescentShader {
  static final _program = ValueNotifier<ui.FragmentProgram?>(null);
  static Future<void>? _loading;

  /// Loads the shader; safe to call more than once.
  static Future<void> preload() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      _program.value = await ui.FragmentProgram.fromAsset(
          'packages/pa_design/shaders/crescent.frag');
    } on Object catch (e) {
      debugPrint('crescent: shader not loaded ($e); plain arcs instead');
    }
  }

  /// Whether the shader is there.
  static bool get available => _program.value != null;
}

/// The glass crescent, [size] tall and wide. Decoration: a screen reader
/// skips it.
class PaCrescent extends StatefulWidget {
  /// The crescent.
  const PaCrescent({
    super.key,
    required this.size,
    this.rise = false,
    this.seeking = false,
  });

  /// Side of its square.
  final double size;

  /// The light comes up once when the crescent appears.
  final bool rise;

  /// Something is being looked for: the light sways along the glass.
  final bool seeking;

  /// How long the light takes to come up.
  static const riseTime = Duration(milliseconds: 1500);

  @override
  State<PaCrescent> createState() => _PaCrescentState();
}

class _PaCrescentState extends State<PaCrescent>
    with SingleTickerProviderStateMixin {
  /// How far the light has come up, how far round it leans.
  final _rise = ValueNotifier<double>(1);
  final _sway = ValueNotifier<double>(0);
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  double _phase = 0;
  bool _still = false, _met = false;
  final _rest = _Rest();

  void _tick(Duration now) {
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, .05);
    _last = now;
    if (_rise.value < 1) {
      _rise.value = math.min(
          1, _rise.value + dt * 1e6 / PaCrescent.riseTime.inMicroseconds);
    }
    if (widget.seeking) {
      _phase += dt * 1.5;
      _sway.value = math.sin(_phase) * .34;
    } else if (_sway.value != 0) {
      // Comes to rest where the light of the page is.
      final next = _sway.value * math.exp(-dt * 5);
      _sway.value = next.abs() < .002 ? 0 : next;
      if (_sway.value == 0) _phase = 0;
    }
    if (_rise.value >= 1 && !widget.seeking && _sway.value == 0) {
      _ticker.stop();
    }
  }

  /// UI-076: in the first frame on Windows the shader would cost the start a
  /// quarter of a second. The moon stands unlit then, and its light comes up
  /// from the moment the lens of the glass is there.
  static bool get _early => PaLiquidGlass.strength.value <= 0;

  void _lensCame() {
    if (!_early && (_rise.value < 1 || widget.seeking)) _run();
  }

  @override
  void initState() {
    super.initState();
    PaLiquidGlass.strength.addListener(_lensCame);
  }

  void _run() {
    if (_still || _early || _ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  bool get _weak =>
      PaGlassSettings.maybeOf(context)?.performance ==
      PaPerformanceProfile.reduced;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = PaMotion.of(context).reduceMotion || _weak;
    if (_still) {
      _ticker.stop();
      _rise.value = 1;
      _sway.value = 0;
    } else {
      if (widget.rise && !_met) _rise.value = 0;
      if (_rise.value < 1 || widget.seeking) _run();
    }
    _met = true;
  }

  @override
  void didUpdateWidget(PaCrescent old) {
    super.didUpdateWidget(old);
    if (widget.seeking && !old.seeking) _run();
  }

  @override
  void dispose() {
    PaLiquidGlass.strength.removeListener(_lensCame);
    _ticker.dispose();
    _rise.dispose();
    _sway.dispose();
    _rest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = PaSpectralDecoration.darkOf(context);
    final settings = PaGlassSettings.maybeOf(context);
    final plain = dark ||
        (settings?.reduceTransparency ?? false) ||
        (MediaQuery.maybeHighContrastOf(context) ?? false);
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _CrescentPainter(
            quiet: plain,
            dark: dark,
            rest: _rest,
            pixel: 1 / MediaQuery.devicePixelRatioOf(context),
            rise: _rise,
            sway: _sway,
            light: _weak ? null : PaLightScope.maybeOf(context),
            box: () {
              final r = context.mounted ? context.findRenderObject() : null;
              return r is RenderBox && r.attached && r.hasSize
                  ? r.localToGlobal(Offset.zero) & r.size
                  : Rect.zero;
            },
          ),
        ),
      ),
    );
  }
}

/// The crescent at rest as a picture: whatever moves beside it, its shader
/// does not run again.
class _Rest {
  ui.Image? _image;
  (double, double, ui.FragmentProgram)? _of;

  ui.Image take(double side, double pixel, ui.FragmentProgram program,
      void Function(Canvas) draw) {
    final key = (side, pixel, program);
    final known = _image;
    if (known != null && _of == key) return known;
    known?.dispose();
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder)..scale(1 / pixel));
    final picture = recorder.endRecording();
    final px = math.max(1, (side / pixel).ceil());
    _of = key;
    final image = _image = picture.toImageSync(px, px);
    picture.dispose();
    return image;
  }

  void dispose() => _image?.dispose();
}

class _CrescentPainter extends CustomPainter {
  _CrescentPainter({
    required this.quiet,
    required this.dark,
    required this.pixel,
    required this.rise,
    required this.sway,
    required this.light,
    required this.box,
    required this.rest,
  }) : super(
          repaint: Listenable.merge([
            PaCrescentShader._program,
            PaLiquidGlass.strength,
            rise,
            sway,
            light,
          ]),
        );

  final bool quiet;
  final bool dark;

  /// One device pixel.
  final double pixel;
  final ValueNotifier<double> rise, sway;
  final PaLight? light;

  /// The crescent in the view, for the light of the pointer.
  final Rect Function() box;
  final _Rest rest;

  /// How far round the light leans: with the pointer to one side of the
  /// place it rests at, half a radian at most.
  double get _turn {
    final to = light?.towards(box()) ?? PaLight.rest;
    if (to == PaLight.rest) return sway.value;
    final by = math.atan2(
      PaLight.rest.dx * to.dy - PaLight.rest.dy * to.dx,
      PaLight.rest.dx * to.dx + PaLight.rest.dy * to.dy,
    );
    return sway.value + math.sin(by / 2) * .5;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    if (s <= 0) return;
    canvas
      ..save()
      ..translate((size.width - s) / 2, (size.height - s) / 2);
    final program = PaCrescentShader._program.value;
    final rise = math.min(this.rise.value, PaLiquidGlass.strength.value);
    if (!quiet && program != null && !_PaCrescentState._early) {
      final turn = _turn;
      final square = Offset.zero & Size.square(s);
      void draw(Canvas canvas) {
        final shader = program.fragmentShader();
        for (final (i, v) in [0.0, 0.0, s, pixel / s, turn, rise].indexed) {
          shader.setFloat(i, v);
        }
        canvas.drawRect(square, Paint()..shader = shader);
        shader.dispose();
      }

      if (turn == 0 && rise >= 1) {
        final image = rest.take(s, pixel, program, draw);
        canvas.drawImageRect(
          image,
          Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
          square,
          Paint()..filterQuality = FilterQuality.medium,
        );
      } else {
        draw(canvas);
      }
      canvas.restore();
      return;
    }
    final up = rise * rise * (3 - 2 * rise);
    final moon =
        Rect.fromCircle(center: Offset(s * .512, s * .495), radius: s * .427);
    final bite =
        Rect.fromCircle(center: Offset(s * .72, s * .3445), radius: s * .365);
    final crescent = Path.combine(
      PathOperation.difference,
      Path()..addOval(moon),
      Path()..addOval(bite),
    );
    final play = _play(Offset(s * .668, s * .433), s * .19);
    for (final (shape, from, to) in [
      (crescent, Offset(s * .1, s * .1), Offset(s * .55, s)),
      (play, Offset(s * .55, s * .26), Offset(s * .84, s * .6)),
    ]) {
      canvas.drawPath(
        shape,
        Paint()
          ..shader = ui.Gradient.linear(
            from,
            to,
            dark
                ? [
                    PaTokens.bgSunken.withValues(alpha: .1),
                    PaTokens.bgSunken.withValues(alpha: .04),
                  ]
                : [
                    Color.lerp(PaTokens.bgSunken, PaTokens.spectralCore,
                        shape == play ? .2 : .1)!,
                    PaTokens.bgSunken,
                  ],
          ),
      );
    }
    if (quiet) {
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (s * .011).clamp(1.0, 2.0)
        ..color = (dark ? PaTokens.bgSunken : PaTokens.spectralCore)
            .withValues(alpha: .7);
      canvas
        ..drawPath(crescent, line)
        ..drawPath(play, line)
        ..restore();
      return;
    }
    // Light gathers on the back of the moon and in the hollow of its bite,
    // and hardly anywhere else.
    canvas
      ..save()
      ..clipPath(crescent)
      // A thread of light round all of it carries the shape to both tips.
      ..drawPath(
        crescent,
        Paint()
          ..style = PaintingStyle.stroke
          ..blendMode = BlendMode.plus
          ..strokeWidth = math.max(1.6, s * .014)
          ..color = PaTokens.spectralCore.withValues(alpha: .2),
      );
    if (up <= 0) {
      canvas
        ..restore()
        ..restore();
      return;
    }
    _edge(canvas, moon, s,
        at: math.pi * .93, reach: 1.0, gain: .75 * up, out: 1);
    _edge(canvas, moon, s, at: math.pi * .3, reach: .6, gain: .6 * up, out: 1);
    _edge(canvas, bite, s,
        at: math.pi * .86, reach: .9, gain: up, out: -1, wide: 1.5);
    canvas.restore();
    // The play sign: a hair of light all round, stronger towards the moon,
    // where it catches one highlight.
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..blendMode = BlendMode.plus;
    for (final (colour, by, alpha) in [
      (PaTokens.spectralOuter, -1.0, .5 * up),
      (PaTokens.spectralInner, 1.0, .45 * up),
      (PaTokens.spectralCore, .0, .8 * up),
    ]) {
      canvas.drawPath(
        play.shift(Offset(by * s * .005, by * s * .003)),
        line
          ..strokeWidth = math.max(1.3, s * .011)
          ..shader = ui.Gradient.linear(
            Offset(s * .6, s * .3),
            Offset(s * .84, s * .5),
            [
              colour.withValues(alpha: alpha),
              colour.withValues(alpha: alpha * .4),
              colour.withValues(alpha: alpha * .85),
            ],
            const [0, .5, 1],
          ),
      );
    }
    final gleam = play.getBounds();
    canvas
      ..save()
      ..clipPath(play)
      ..drawPath(
        play,
        Paint()
          ..style = PaintingStyle.stroke
          ..blendMode = BlendMode.plus
          ..strokeWidth = s * .05
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * .012)
          ..shader = ui.Gradient.radial(
            Offset(gleam.left, gleam.top + gleam.height * .22),
            s * .12,
            [
              PaTokens.spectralCore.withValues(alpha: .8 * up),
              PaTokens.spectralOuter.withValues(alpha: .35 * up),
              PaTokens.spectralOuter.withValues(alpha: 0),
            ],
            const [0, .45, 1],
          ),
      )
      ..restore();
    canvas.restore();
  }

  /// An arc of light along [circle] round the angle [at]: a white core with
  /// the cold and the warm side a little apart, thinning out to its ends.
  void _edge(
    Canvas canvas,
    Rect circle,
    double s, {
    required double at,
    required double reach,
    required double gain,
    required double out,
    double wide = 1,
  }) {
    final w = s * .013 * wide;
    void line(Color colour, double alpha, double shift, double width,
        [double blur = 0]) {
      final r = circle.inflate(-shift * out);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..blendMode = BlendMode.plus
        ..shader = ui.Gradient.sweep(
          circle.center,
          [
            colour.withValues(alpha: 0),
            colour.withValues(alpha: alpha * gain * .35),
            colour.withValues(alpha: alpha * gain),
            colour.withValues(alpha: alpha * gain * .35),
            colour.withValues(alpha: 0),
          ],
          const [0, .28, .5, .72, 1],
          TileMode.clamp,
          at - reach,
          at + reach,
        );
      if (blur > 0) paint.maskFilter = MaskFilter.blur(BlurStyle.normal, blur);
      canvas.drawArc(r, at - reach, reach * 2, false, paint);
    }

    line(PaTokens.spectralOuter, .3, w * 1.6, w * 3.2, w * 1.6);
    line(PaTokens.spectralOuter, .85, w * .55, w * .9, w * .25);
    line(PaTokens.spectralInner, .8, w * 2.1, w * .9, w * .3);
    line(PaTokens.spectralCore, .95, w * 1.3, w * .9, w * .18);
  }

  /// A triangle with round corners, its centre of weight at [at].
  static Path _play(Offset at, double r) {
    final corners = [
      for (final a in [math.pi, -math.pi / 3, math.pi / 3])
        a == math.pi
            ? at + Offset(r, 0)
            : at + Offset(math.cos(a + math.pi) * r, math.sin(a) * r),
    ];
    final path = Path();
    const round = .24;
    for (var i = 0; i < 3; i++) {
      final a = corners[i], b = corners[(i + 1) % 3], z = corners[(i + 2) % 3];
      final from = Offset.lerp(a, z, round)!, to = Offset.lerp(a, b, round)!;
      i == 0 ? path.moveTo(from.dx, from.dy) : path.lineTo(from.dx, from.dy);
      path.quadraticBezierTo(a.dx, a.dy, to.dx, to.dy);
    }
    return path..close();
  }

  @override
  bool shouldRepaint(_CrescentPainter old) =>
      old.quiet != quiet ||
      old.dark != dark ||
      old.pixel != pixel ||
      old.light != light;
}
