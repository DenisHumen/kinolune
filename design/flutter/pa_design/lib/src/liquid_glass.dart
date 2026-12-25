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
import 'package:flutter/widgets.dart';

import 'drops.dart';
import 'spectral.dart';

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
    this.ceiling = 0,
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

  /// The same lens at [k] of its power: near 0 it neither bends nor lights
  /// nor holds anything back.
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
        spectral: spectral * k,
        // The higher the limit, the less it holds back.
        ceiling: ceiling / math.max(k, 1e-3),
      );

  /// Strength of the spectral edge (DSN-053), see spectral.dart.
  final double spectral;

  /// The brightest the glass lets anything behind it get (sRGB luma), so
  /// light text on it keeps its contrast over a white picture while dark
  /// pictures pass clear. Below 0: the darkest, for dark text. 0: no limit.
  final double ceiling;

  /// The same lens with another strength of its edge.
  PaLiquidOptics lit(double by) => by == 1 ? this : _with(spectral * by);

  PaLiquidOptics _with(double spectral) => PaLiquidOptics(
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
        topReflection: topReflection,
        topBase: topBase,
        spectral: spectral,
        ceiling: ceiling,
      );

  /// The same lens for a light veil ([tint]): there the words are dark, so
  /// dark content is held back instead of bright.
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
          ceiling: -ceiling,
        );

  /// Chips, controls and the player's OSD: nearly clear, the lens shows.
  static const thin = PaLiquidOptics(
      frost: 0.3, rim: 0.12, fresnel: 0.25, spectral: 0.9, ceiling: 0.38);

  /// Panels, menus, bars.
  static const regular = PaLiquidOptics(
      frost: 0.45,
      magnify: 0.04,
      dispersion: 0.1,
      rim: 0.1,
      fresnel: 0.2,
      spectral: 0.8,
      ceiling: 0.29);

  /// Sheets and dialogs: text sits on it, so more frost and less bend.
  static const thick = PaLiquidOptics(
      frost: 0.6,
      refract: 28,
      magnify: 0.02,
      dispersion: 0.08,
      rim: 0.08,
      fresnel: 0.15,
      spectral: 0.7,
      ceiling: 0.3);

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
      ceiling: 0.32);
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
  /// The tests of this package name the shader by its own path in [asset].
  static Future<void> preload(
          {String asset = 'packages/pa_design/shaders/liquid_glass.frag'}) =>
      _loading ??= _load(asset);

  static Future<void> _load(String asset) async {
    try {
      _program = await ui.FragmentProgram.fromAsset(asset);
    } on Object catch (e) {
      debugPrint('liquid glass: shader not loaded ($e); frosted glass instead');
    }
  }

  /// Whether glass can be drawn with refraction now.
  static bool get available =>
      enabled &&
      (debugFilter != null ||
          debugAvailable ||
          _program != null && ui.ImageFilter.isShaderFilterSupported);

  /// For tests, where no shader runs: draw the panels as [available] glass
  /// does. Only with [strength] at 0.
  @visibleForTesting
  static bool debugAvailable = false;

  /// For tests on a renderer without shader filters: drawn in place of the
  /// lens, so where the lens lies can be checked anywhere.
  @visibleForTesting
  static ui.ImageFilter? debugFilter;

  /// For tests: forget the loaded shader.
  @visibleForTesting
  static void reset() {
    debugAvailable = false;
    _program = null;
    _loading = null;
    enabled = true;
    strength.value = 1;
    debugFilter = null;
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
    this.drops = const [],
    this.blend = 0,
    this.bleed = EdgeInsets.zero,
    super.child,
  }) : plain = plain ?? tint;

  /// Shapes of the glass inside the box (DSN-053); empty: the whole box.
  final List<PaDrop> drops;

  /// Reach of the neck between two drops, logical px.
  final double blend;

  /// How far the glass goes on past the box, logical px: a sheet at the
  /// bottom of the window is the upper part of a larger pane, so its lower
  /// corners and their rim lie out of sight. The box clips it.
  final EdgeInsets bleed;

  /// Corner radius (one for all corners of the pane).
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
        devicePixelRatio: _pixelRatio(context),
      )
        ..drops = drops
        ..blend = blend
        ..bleed = bleed
        ..light = PaLightScope.maybeOf(context);

  @override
  void updateRenderObject(BuildContext context, RenderPaLiquidBackdrop r) {
    r
      ..radius = radius
      ..optics = optics
      ..blurSigma = blurSigma
      ..saturation = saturation
      ..tint = tint
      ..plain = plain
      ..drops = drops
      ..blend = blend
      ..bleed = bleed
      ..light = PaLightScope.maybeOf(context)
      ..devicePixelRatio = _pixelRatio(context);
  }

  /// The one of the window. A canvas that is drawn enlarged («TV mode» of a
  /// computer) gives its pages a larger one, for the pictures they decode;
  /// the lens finds that enlargement in its place on the screen, and counted
  /// twice it read outside the window and drew black.
  static double _pixelRatio(BuildContext context) {
    final page = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return View.maybeOf(context)?.devicePixelRatio ?? page;
  }
}

/// Render object of [PaLiquidBackdrop].
///
/// The shader reads the backdrop in physical pixels of the whole view, so
/// it needs this box's rect there. An ancestor may move the box without
/// repainting it (a page growing out of its poster, a scrolling list), so
/// the rect is read while the scene is put together ([_LensLayer]): the lens
/// is where the box is in every frame, never a frame late.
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

  List<PaDrop> _drops = const [];
  set drops(List<PaDrop> v) => _set(!listEquals(_drops, v), () => _drops = v);

  double _blend = 0;
  set blend(double v) => _set(_blend != v, () => _blend = v);

  EdgeInsets _bleed = EdgeInsets.zero;
  set bleed(EdgeInsets v) => _set(_bleed != v, () => _bleed = v);

  /// The light of the scene: the edge leans to it.
  PaLight? _light;
  set light(PaLight? v) {
    if (v == _light) return;
    if (attached) _light?.removeListener(_lightMoved);
    _light = v;
    if (attached) v?.addListener(_lightMoved);
    markNeedsPaint();
  }

  Offset _drawnLight = PaLight.rest;

  /// In coarse steps: every step draws the backdrop again.
  void _lightMoved() {
    if (!hasSize || _optics.spectral <= 0) return;
    if ((_towards() - _drawnLight).distance > .04) markNeedsPaint();
  }

  Offset _towards() =>
      _light?.towards(MatrixUtils.transformRect(
          getTransformTo(null), Offset.zero & size)) ??
      PaLight.rest;

  double _dpr;
  set devicePixelRatio(double v) => _set(_dpr != v, () => _dpr = v);

  void _set(bool changed, VoidCallback apply) {
    if (!changed) return;
    apply();
    markNeedsPaint();
  }

  final _clip = LayerHandle<ClipRRectLayer>();
  final _clipDrops = LayerHandle<ClipPathLayer>();
  final _filter = LayerHandle<_LensLayer>();
  ui.FragmentShader? _shader;
  ui.ImageFilter? _lens;
  Rect? _lensRect;

  /// Where the lens was last drawn, physical px of the view.
  @visibleForTesting
  Rect? get debugLensRect => _lensRect;

  /// Height (logical px) up to which the glass is shaded as one lens.
  static const double lensHeight = 72;

  @override
  bool get alwaysNeedsCompositing => true;

  /// The pane of glass in physical pixels of the view.
  Rect _globalRect() {
    final r = MatrixUtils.transformRect(
        getTransformTo(null), _bleed.inflateRect(Offset.zero & size));
    return Rect.fromLTRB(
        r.left * _dpr, r.top * _dpr, r.right * _dpr, r.bottom * _dpr);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final local = Offset.zero & size;
    if (PaLiquidGlass.strength.value <= 0) {
      _clip.layer = null;
      _clipDrops.layer = null;
      _filter.layer = null;
      final paint = Paint()..color = _plain;
      if (_drops.isEmpty) {
        context.canvas.drawRRect(_corners(local).shift(offset), paint);
      } else {
        context.canvas
            .drawPath(PaDrop.outline(_drops, _blend).shift(offset), paint);
      }
      super.paint(context, offset);
      return;
    }
    if (!PaLiquidGlass.available || size.isEmpty) {
      super.paint(context, offset);
      return;
    }
    _lens = null; // Something of the lens itself may have changed.
    void body(PaintingContext context, Offset offset) => context.pushLayer(
        _filter.layer ??= _LensLayer(this), super.paint, offset);
    if (_drops.isNotEmpty) {
      _clip.layer = null;
      _clipDrops.layer = context.pushClipPath(
        needsCompositing,
        offset,
        local,
        PaDrop.outline(_drops, _blend),
        body,
        oldLayer: _clipDrops.layer,
      );
      return;
    }
    _clipDrops.layer = null;
    _clip.layer = context.pushClipRRect(
      needsCompositing,
      offset,
      local,
      _bleed == EdgeInsets.zero
          ? RRect.fromRectAndRadius(
              local, Radius.circular(math.min(_radius, size.shortestSide / 2)))
          : _corners(local),
      body,
      oldLayer: _clip.layer,
    );
  }

  /// The corners of the pane that lie inside the box.
  RRect _corners(Rect local) {
    final r = Radius.circular(math.min(_radius, size.shortestSide / 2));
    Radius at(double x, double y) => x > 0 || y > 0 ? Radius.zero : r;
    return RRect.fromRectAndCorners(
      local,
      topLeft: at(_bleed.left, _bleed.top),
      topRight: at(_bleed.right, _bleed.top),
      bottomLeft: at(_bleed.left, _bleed.bottom),
      bottomRight: at(_bleed.right, _bleed.bottom),
    );
  }

  /// The lens where the box is now; made anew only when it has moved.
  ui.ImageFilter _lensNow() {
    final global = _globalRect();
    final known = _lens;
    if (known != null && global == _lensRect) return known;
    _lensRect = global;
    final own = size.height + _bleed.vertical;
    final scale = own > 0 ? global.height / (own * _dpr) : 1.0;
    final r = math.min(_radius, size.shortestSide / 2);
    return _lens = PaLiquidGlass.debugFilter ??
        _imageFilter(PaLiquidGlass._program!, global, r * _dpr * scale, scale);
  }

  ui.ImageFilter _imageFilter(
      ui.FragmentProgram program, Rect g, double radiusPx, double scale) {
    final k = PaLiquidGlass.strength.value.clamp(0.0, 1.0);
    final o = k == 1 ? _optics : _optics.scaled(k);
    final tint = k == 1 ? _tint : Color.lerp(_plain, _tint, k)!;
    // The filter takes a copy of the values: one shader serves every frame.
    final shader = _shader ??= program.fragmentShader();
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
    f(o.spectral);
    f(o.ceiling);
    _drawnLight = _towards();
    f(_drawnLight.dx);
    f(_drawnLight.dy);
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
    final view = switch (owner?.rootNode) {
      final RenderView v => v.size * _dpr,
      _ => Size(g.right, g.bottom),
    };
    f(view.width);
    f(view.height);
    final lens = ui.ImageFilter.shader(shader);
    final sigma = _blurSigma * _dpr * scale * k;
    if (sigma <= 0.3) return lens;
    return ui.ImageFilter.compose(
      outer: lens,
      inner: ui.ImageFilter.blur(
          sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.mirror),
    );
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _light?.addListener(_lightMoved);
    PaLiquidGlass.strength.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _light?.removeListener(_lightMoved);
    PaLiquidGlass.strength.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    _clipDrops.layer = null;
    _filter.layer = null;
    _shader?.dispose();
    super.dispose();
  }
}

/// The backdrop filter of a [RenderPaLiquidBackdrop], placed while the scene
/// is put together: by then everything above the box is where this frame
/// shows it. It is never kept from the frame before, or it would not be asked.
class _LensLayer extends BackdropFilterLayer {
  _LensLayer(this.box);

  final RenderPaLiquidBackdrop box;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  ui.ImageFilter? get filter => box._lensNow();
}
