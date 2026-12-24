// SPDX-License-Identifier: MPL-2.0
//
// Liquid glass with refraction (DSN-050): the lens of shaders/liquid_glass.frag
// (optics ported from Liquid Glass UI, MIT) run over the backdrop as an
// ImageFilter.shader. Where the engine cannot run a shader as an image
// filter (Skia backends, the test renderer) or the shader is not loaded,
// PaGlass keeps its blur-and-tint recipe.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Optics of one thickness of glass, in the engine's design units (a lens
/// is shaded 120 units tall; see the shader).
@immutable
class PaLiquidOptics {
  /// Optics with the engine's names.
  const PaLiquidOptics({
    required this.frost,
    this.bevel = 62,
    this.refract = 37,
    this.magnify = 0.12,
    this.dispersion = 0.12,
    this.bendCurve = 1.6,
    this.edgeBand = 0.35,
    this.rim = 0.55,
    this.rimWidth = 1,
    this.fresnel = 1,
    this.inner = 0.1,
    this.caustic = 0.08,
    this.topReflection = 0.3,
    this.topBase = 0.02,
  });

  /// Share of the `glass.<level>.blur` token kept under the lens: Liquid
  /// Glass is clearer than the frosted materials before it.
  final double frost;

  /// Width of the bevel (kept within 1.2 × the corner radius).
  final double bevel;

  /// How far the rim bends the backdrop inwards.
  final double refract;

  /// How much the middle is magnified.
  final double magnify;

  /// How far apart the colours are read along the bend.
  final double dispersion;

  /// Falloff of the bend from the rim.
  final double bendCurve;

  /// Depth of the bend band, as a share of the bevel.
  final double edgeBand;

  /// Rim light.
  final double rim;

  /// Width of the rim light.
  final double rimWidth;

  /// Fresnel light along the rim that faces the light.
  final double fresnel;

  /// Shading just inside the rim.
  final double inner;

  /// Warm light gathering inside the bottom edge.
  final double caustic;

  /// Reflection along the top.
  final double topReflection;

  /// Reflection over the whole face.
  final double topBase;

  /// The same lens at [k] of its power: at 0 it neither bends nor lights.
  PaLiquidOptics scaled(double k) => PaLiquidOptics(
        frost: frost,
        bevel: bevel,
        refract: refract * k,
        magnify: magnify * k,
        dispersion: dispersion * k,
        bendCurve: bendCurve,
        edgeBand: edgeBand,
        rim: rim * k,
        rimWidth: rimWidth,
        fresnel: fresnel * k,
        inner: inner * k,
        caustic: caustic * k,
        topReflection: topReflection * k,
        topBase: topBase * k,
      );

  /// Chips, controls and the player's OSD: nearly clear, the lens shows.
  static const thin = PaLiquidOptics(frost: 0.15);

  /// Panels, menus, bars.
  static const regular =
      PaLiquidOptics(frost: 0.35, magnify: 0.06, dispersion: 0.08);

  /// Sheets and dialogs: text sits on it, so more frost and less bend.
  static const thick =
      PaLiquidOptics(frost: 0.55, refract: 28, magnify: 0.03, dispersion: 0.05);
}

/// The liquid glass shader, loaded once for the app.
abstract final class PaLiquidGlass {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// Turns refraction off everywhere (a setting, tests, a misbehaving GPU).
  static bool enabled = true;

  /// How much of the lens is drawn, 0 to 1. At 0 a panel shows its veil
  /// alone and no shader runs: for the first frame of an app where compiling
  /// it is slow (UI-076). The place and the content of a panel do not depend
  /// on it.
  static final strength = ValueNotifier<double>(1);

  /// Loads the shader; safe to call more than once. The app awaits it
  /// before its first frame so the glass does not change under the eye.
  static Future<void> preload() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(
          'packages/pa_design/shaders/liquid_glass.frag');
    } on Object catch (e) {
      debugPrint('liquid glass: shader not loaded ($e); frosted glass instead');
    }
  }

  /// Whether glass can be drawn with refraction now.
  static bool get available =>
      enabled &&
      (_program != null && ui.ImageFilter.isShaderFilterSupported ||
          debugAvailable);

  /// For tests, where no shader runs: draw the panels as [available] glass
  /// does. Only with [strength] at 0.
  @visibleForTesting
  static bool debugAvailable = false;

  /// For tests: forget the loaded shader.
  @visibleForTesting
  static void reset() {
    debugAvailable = false;
    _program = null;
    _loading = null;
    enabled = true;
    strength.value = 1;
  }
}

/// Paints [child] over the backdrop seen through a lens of liquid glass,
/// clipped to [radius]. Use [PaGlass]: it picks this or the frosted recipe.
class PaLiquidBackdrop extends SingleChildRenderObjectWidget {
  /// A lens over the backdrop of [child]'s box.
  const PaLiquidBackdrop({
    super.key,
    required this.radius,
    required this.optics,
    required this.blurSigma,
    required this.saturation,
    required this.tint,
    Color? plain,
    super.child,
  }) : plain = plain ?? tint;

  /// Corner radius (one for all corners).
  final double radius;

  /// The lens.
  final PaLiquidOptics optics;

  /// Gaussian deviation of the frost under the lens, logical px.
  final double blurSigma;

  /// Saturation of what shows through.
  final double saturation;

  /// Veil over the glass (the `glass.<level>.tint` token).
  final Color tint;

  /// The veil while there is no lens ([PaLiquidGlass.strength] is 0): nothing
  /// is blurred under it then, so text on the panel may need more of it. It
  /// turns into [tint] as the lens grows in.
  final Color plain;

  @override
  RenderPaLiquidBackdrop createRenderObject(BuildContext context) =>
      RenderPaLiquidBackdrop(
        radius: radius,
        optics: optics,
        blurSigma: blurSigma,
        saturation: saturation,
        tint: tint,
        plain: plain,
        devicePixelRatio: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
      );

  @override
  void updateRenderObject(BuildContext context, RenderPaLiquidBackdrop r) {
    r
      ..radius = radius
      ..optics = optics
      ..blurSigma = blurSigma
      ..saturation = saturation
      ..tint = tint
      ..plain = plain
      ..devicePixelRatio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
  }
}

/// Render object of [PaLiquidBackdrop].
///
/// The shader reads the backdrop in physical pixels of the whole view, so
/// it needs this box's rect there. It is worked out on every paint; when
/// an ancestor moves the box without repainting it (a transition, a
/// scroll by a transform layer), a check after the frame repaints the
/// box, so the lens follows one frame late at most.
class RenderPaLiquidBackdrop extends RenderProxyBox {
  /// The render object.
  RenderPaLiquidBackdrop({
    required double radius,
    required PaLiquidOptics optics,
    required double blurSigma,
    required double saturation,
    required Color tint,
    required Color plain,
    required double devicePixelRatio,
  })  : _radius = radius,
        _optics = optics,
        _blurSigma = blurSigma,
        _saturation = saturation,
        _tint = tint,
        _plain = plain,
        _dpr = devicePixelRatio;

  double _radius;
  set radius(double v) => _set(_radius != v, () => _radius = v);

  PaLiquidOptics _optics;
  set optics(PaLiquidOptics v) => _set(_optics != v, () => _optics = v);

  double _blurSigma;
  set blurSigma(double v) => _set(_blurSigma != v, () => _blurSigma = v);

  double _saturation;
  set saturation(double v) => _set(_saturation != v, () => _saturation = v);

  Color _tint;
  set tint(Color v) => _set(_tint != v, () => _tint = v);

  Color _plain;
  set plain(Color v) => _set(_plain != v, () => _plain = v);

  double _dpr;
  set devicePixelRatio(double v) => _set(_dpr != v, () => _dpr = v);

  void _set(bool changed, VoidCallback apply) {
    if (!changed) return;
    apply();
    markNeedsPaint();
  }

  final _clip = LayerHandle<ClipRRectLayer>();
  final _filter = LayerHandle<BackdropFilterLayer>();
  Rect? _paintedRect;
  bool _watching = false;

  /// Height (logical px) up to which the glass is shaded as one lens.
  static const double lensHeight = 72;

  @override
  bool get alwaysNeedsCompositing => true;

  /// This box in physical pixels of the view.
  Rect _globalRect() {
    final r =
        MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size);
    return Rect.fromLTRB(
        r.left * _dpr, r.top * _dpr, r.right * _dpr, r.bottom * _dpr);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (PaLiquidGlass.strength.value <= 0) {
      final box = offset & size;
      final r = Radius.circular(math.min(_radius, size.shortestSide / 2));
      _clip.layer = null;
      _filter.layer = null;
      context.canvas
          .drawRRect(RRect.fromRectAndRadius(box, r), Paint()..color = _plain);
      super.paint(context, offset);
      return;
    }
    final program = PaLiquidGlass._program;
    if (program == null || size.isEmpty) {
      super.paint(context, offset);
      return;
    }
    final global = _globalRect();
    _paintedRect = global;
    final scale = size.height > 0 ? global.height / (size.height * _dpr) : 1.0;
    final local = Offset.zero & size;
    final r = math.min(_radius, size.shortestSide / 2);
    _clip.layer = context.pushClipRRect(
      needsCompositing,
      offset,
      local,
      RRect.fromRectAndRadius(local, Radius.circular(r)),
      (context, offset) {
        final filter = _filter.layer ??= BackdropFilterLayer();
        filter.filter = _imageFilter(program, global, r * _dpr * scale, scale);
        context.pushLayer(filter, super.paint, offset);
      },
      oldLayer: _clip.layer,
    );
  }

  ui.ImageFilter _imageFilter(
      ui.FragmentProgram program, Rect g, double radiusPx, double scale) {
    final k = PaLiquidGlass.strength.value.clamp(0.0, 1.0);
    final o = k == 1 ? _optics : _optics.scaled(k);
    final tint = k == 1 ? _tint : Color.lerp(_plain, _tint, k)!;
    final shader = program.fragmentShader();
    // The engine shades a lens 120 units tall. A control is one lens; a
    // panel taller than [lensHeight] keeps the bevel of a lens that tall,
    // so its rim is as narrow as a button's and the middle stays flat.
    final unit =
        math.max(math.min(g.shortestSide, lensHeight * _dpr * scale), 1) / 120;
    var i = 2; // uSize: set by the engine
    void f(double v) => shader.setFloat(i++, v);
    f(g.left);
    f(g.top);
    f(g.width);
    f(g.height);
    f(radiusPx);
    f(unit);
    f(o.bevel);
    f(o.refract);
    f(o.magnify);
    f(o.dispersion);
    f(o.bendCurve);
    f(o.edgeBand);
    f(o.rim);
    f(o.rimWidth);
    f(o.fresnel);
    f(o.inner);
    f(o.caustic);
    f(o.topReflection);
    f(o.topBase);
    f(1 + (_saturation - 1) * k);
    // The light comes from the upper left, as on Apple's glass.
    f(-0.6);
    f(-0.8);
    f(0);
    f(tint.r);
    f(tint.g);
    f(tint.b);
    f(tint.a);
    f(_dpr * scale);
    final lens = ui.ImageFilter.shader(shader);
    final sigma = _blurSigma * _dpr * scale * k;
    if (sigma <= 0.3) return lens;
    return ui.ImageFilter.compose(
      outer: lens,
      inner: ui.ImageFilter.blur(
          sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.mirror),
    );
  }

  /// Repaint when the box has moved on screen without being repainted:
  /// checked after every frame the app draws anyway (none is asked for).
  void _scheduleCheck() {
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _watching = false;
      if (!attached) return;
      if (hasSize && _paintedRect != null && _globalRect() != _paintedRect)
        markNeedsPaint();
      _scheduleCheck();
    });
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    PaLiquidGlass.strength.addListener(markNeedsPaint);
    _scheduleCheck();
  }

  @override
  void detach() {
    PaLiquidGlass.strength.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    _filter.layer = null;
    super.dispose();
  }
}
