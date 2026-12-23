// SPDX-License-Identifier: MPL-2.0
//
// Liquid glass with refraction (DSN-050): the lens of shaders/liquid_glass.frag
// (optics ported from Liquid Glass UI, MIT) run over the backdrop as an
// ImageFilter.shader. Where the engine cannot run a shader as an image
// filter (Skia backends, the test renderer) or the shader is not loaded,
// PaGlass keeps its blur-and-tint recipe.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'drops.dart';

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
    this.spectral = 0,
    this.shade = 0,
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

  /// Dispersed light in the edge: blue, white, amber (DSN-053).
  final double spectral;

  /// How much bright content behind the glass is held back, so that labels
  /// read over a white picture while dark colours stay as they are.
  final double shade;

  /// The same lens for a light veil ([tint]): there the words are dark, so
  /// bright content is not held back.
  PaLiquidOptics over(Color tint) => tint.computeLuminance() < .4
      ? this
      : PaLiquidOptics(
          frost: frost,
          bevel: bevel,
          refract: refract,
          magnify: magnify,
          dispersion: dispersion,
          bendCurve: bendCurve,
          edgeBand: edgeBand,
          rim: rim,
          rimWidth: rimWidth,
          fresnel: fresnel,
          inner: inner,
          caustic: caustic,
          topReflection: 0,
          topBase: 0,
          spectral: spectral * .6,
        );

  /// Chips, controls and the player's OSD: nearly clear, the lens shows.
  static const thin = PaLiquidOptics(
      frost: 0.3, rim: 0.12, fresnel: 0.25, spectral: 0.9, shade: 0.9);

  /// Panels, menus, bars.
  static const regular = PaLiquidOptics(
      frost: 0.45,
      magnify: 0.04,
      dispersion: 0.1,
      rim: 0.1,
      fresnel: 0.2,
      spectral: 0.8,
      shade: 1.1);

  /// Sheets and dialogs: text sits on it, so more frost and less bend.
  static const thick = PaLiquidOptics(
      frost: 0.6,
      refract: 28,
      magnify: 0.02,
      dispersion: 0.08,
      rim: 0.08,
      fresnel: 0.15,
      spectral: 0.7,
      shade: 1.4);

  /// Floating controls (DSN-053, [PaGlassDrops]): almost black, optical, a
  /// clear spectral edge.
  static const control = PaLiquidOptics(
      frost: 0.32,
      refract: 30,
      magnify: 0,
      dispersion: 0.3,
      rim: 0.08,
      fresnel: 0.12,
      inner: 0.03,
      caustic: 0.02,
      topReflection: 0.12,
      spectral: 1,
      shade: 1.55);
}

/// The liquid glass shader, loaded once for the app.
abstract final class PaLiquidGlass {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// Turns refraction off everywhere (a setting, tests, a misbehaving GPU).
  static bool enabled = true;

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
      enabled && _program != null && ui.ImageFilter.isShaderFilterSupported;

  /// For tests: forget the loaded shader.
  @visibleForTesting
  static void reset() {
    _program = null;
    _loading = null;
    enabled = true;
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
    this.drops = const [],
    this.blend = 0,
    this.glint = -.5,
    super.child,
  });

  /// Shapes of the glass inside the box (DSN-053); empty: the whole box.
  final List<PaDrop> drops;

  /// Reach of the neck between two drops, logical px.
  final double blend;

  /// Where the light sits along the glass, -1 (start) to 1 (end).
  final double glint;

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

  @override
  RenderPaLiquidBackdrop createRenderObject(BuildContext context) =>
      RenderPaLiquidBackdrop(
        radius: radius,
        optics: optics,
        blurSigma: blurSigma,
        saturation: saturation,
        tint: tint,
        devicePixelRatio: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
      )
        ..drops = drops
        ..blend = blend
        ..glint = glint;

  @override
  void updateRenderObject(BuildContext context, RenderPaLiquidBackdrop r) {
    r
      ..radius = radius
      ..optics = optics
      ..blurSigma = blurSigma
      ..saturation = saturation
      ..tint = tint
      ..drops = drops
      ..blend = blend
      ..glint = glint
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
    required double devicePixelRatio,
  })  : _radius = radius,
        _optics = optics,
        _blurSigma = blurSigma,
        _saturation = saturation,
        _tint = tint,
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

  List<PaDrop> _drops = const [];
  set drops(List<PaDrop> v) => _set(!listEquals(_drops, v), () => _drops = v);

  double _blend = 0;
  set blend(double v) => _set(_blend != v, () => _blend = v);

  double _glint = -.5;
  set glint(double v) => _set(_glint != v, () => _glint = v);

  double _dpr;
  set devicePixelRatio(double v) => _set(_dpr != v, () => _dpr = v);

  void _set(bool changed, VoidCallback apply) {
    if (!changed) return;
    apply();
    markNeedsPaint();
  }

  final _clip = LayerHandle<ClipRRectLayer>();
  final _clipDrops = LayerHandle<ClipPathLayer>();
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
    if (_drops.isNotEmpty) {
      _clip.layer = null;
      _clipDrops.layer = context.pushClipPath(
        needsCompositing,
        offset,
        local,
        PaDrop.outline(_drops, _blend),
        (context, offset) {
          final filter = _filter.layer ??= BackdropFilterLayer();
          filter.filter =
              _imageFilter(program, global, r * _dpr * scale, scale);
          context.pushLayer(filter, super.paint, offset);
        },
        oldLayer: _clipDrops.layer,
      );
      return;
    }
    _clipDrops.layer = null;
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
    final o = _optics;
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
    f(_saturation);
    // The light comes from the upper left, as on Apple's glass.
    f(-0.6);
    f(-0.8);
    f(0);
    f(_tint.r);
    f(_tint.g);
    f(_tint.b);
    f(_tint.a);
    f(_dpr * scale);
    f(o.spectral);
    f(o.shade);
    f(_glint);
    final drops = _drops.take(4).toList();
    f(drops.length.toDouble());
    final px = _dpr * scale;
    f(_blend * px);
    for (var d = 0; d < 4; d++) {
      final rect = d < drops.length ? drops[d].rect : Rect.zero;
      f(g.left + rect.left * px);
      f(g.top + rect.top * px);
      f(rect.width * px);
      f(rect.height * px);
    }
    for (var d = 0; d < 4; d++) {
      f(d < drops.length ? drops[d].radius * px : 0);
    }
    final lens = ui.ImageFilter.shader(shader);
    final sigma = _blurSigma * _dpr * scale;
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
    _scheduleCheck();
  }

  @override
  void dispose() {
    _clip.layer = null;
    _clipDrops.layer = null;
    _filter.layer = null;
    super.dispose();
  }
}
