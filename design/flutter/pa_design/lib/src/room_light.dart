// SPDX-License-Identifier: MPL-2.0
//
// The light of the room (DSN-053): the art on the screen is the
// only lamp. Its picture, reduced to a grid of lamps, lights the page around
// it the way a screen lights the wall and the floor of a dark room — the
// model of the site's first screen (112 lamps, 14 × 8).
//
// [PaRoomField] works the light out once per picture, on a small grid, in
// linear light; drawing it is one textured quad ([PaRoomLightPainter]), so
// it costs the same on a phone and on a TV and nothing while it stands.
// The light ends at a ceiling worked out from the colours of the palette
// ([PaRoomField.ceilingFor]): small text keeps 4.5:1 anywhere on it, whatever
// the film.

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'room_glow.dart';

typedef _FieldKey = (Object, int, double);

/// The lamps of one picture and the light they throw.
@immutable
class PaRoomField {
  const PaRoomField._(this.image, this.mean);

  /// The light on [area], as square roots of linear-in-sRGB steps of
  /// [scale]: `value² × scale`.
  final ui.Image image;

  /// The mean colour of the light just under the screen: rims, shadows and
  /// edges that catch it take this one.
  final Color mean;

  /// Lamps across and down.
  static const int columns = 14, rows = 8;

  /// Grid the light is worked out on.
  static const int width = 72, height = 60;

  /// The brightest value a texel stands for.
  static const double scale = .5;

  /// The part of the room the field covers, in units of the screen: the
  /// screen itself is `Rect.fromLTWH(0, 0, 1, 1)` (its own width and
  /// height).
  static const Rect area = Rect.fromLTRB(-.7, -1, 1.7, 2.2);

  /// How far below the top of the screen (in its heights) the light is gone:
  /// of a film without colour and of a colourful one. It is a pool near the
  /// picture, not a tint of the whole page: the rows below it lie in the dark.
  static const double greyReach = 1.3, colourReach = 1.95;

  /// The brightest light (its luminance, 0..1) that leaves each of [words] at
  /// 4.5:1 on a page of [base], also under the matte of the panel it lies on
  /// (a colour over the page; transparent on the bare page). Whatever the
  /// hue: light is added to the page channel by channel, and a hue the eye
  /// sees well costs more contrast. Words that miss 4.5:1 without any light
  /// set no limit. [most]: no brighter than this whatever the words are.
  static double ceilingFor(
    Color base,
    List<(Color text, Color matte)> words, {
    double most = .03,
  }) {
    const hues = [
      (1.0, 1.0, 1.0), (1.0, .0, .0), (.0, 1.0, .0), (.0, .0, 1.0), //
      (1.0, .5, .0), (1.0, 1.0, .0), (.0, 1.0, 1.0), (1.0, .0, 1.0), //
      (.5, .5, 1.0), (1.0, .7, .4), //
    ];
    double contrast(
        double l, (double, double, double) hue, Color text, Color matte) {
      final (r, g, b) = hue;
      final k = l / (.2126 * r + .7152 * g + .0722 * b);
      // One step of noise on top, as the shader draws it.
      double on(double base, double c) => math.min(1,
          base + math.pow(math.min(c * k, 1), 1 / 2.2) * (1 - base) + 1 / 255);
      final page = Color.alphaBlend(
          matte,
          Color.from(
              alpha: 1,
              red: on(base.r, r),
              green: on(base.g, g),
              blue: on(base.b, b)));
      final a = Color.alphaBlend(text, page).computeLuminance();
      final c = page.computeLuminance();
      return (math.max(a, c) + .05) / (math.min(a, c) + .05);
    }

    var ceiling = most;
    for (final (text, matte) in words) {
      if (contrast(0, hues.first, text, matte) < 4.5) continue;
      for (final hue in hues) {
        var lo = 0.0, hi = ceiling;
        if (contrast(hi, hue, text, matte) >= 4.5) continue;
        for (var i = 0; i < 24; i++) {
          final mid = (lo + hi) / 2;
          contrast(mid, hue, text, matte) >= 4.5 ? lo = mid : hi = mid;
        }
        ceiling = lo;
      }
    }
    return ceiling;
  }

  /// How strong the light of a picture without any colour is.
  static const double greyStrength = .34;

  /// Where a field has to be drawn for a screen standing in [screen].
  static Rect place(Rect screen) => Rect.fromLTRB(
        screen.left + area.left * screen.width,
        screen.top + area.top * screen.height,
        screen.left + area.right * screen.width,
        screen.top + area.bottom * screen.height,
      );

  /// The light of [rgba] (straight, 8 bits) of [w] × [h] pixels on a screen
  /// of [aspect], never brighter than [ceiling]. Pure: runs in an isolate.
  static Uint8List compute(
      Uint8List rgba, int w, int h, double aspect, double ceiling) {
    double lin(num v) => math.pow(v / 255, 2.2).toDouble();
    // The lamps: the mean of each cell in linear light, a little more
    // saturated (light on a wall greys out).
    const n = columns * rows;
    final lr = Float64List(n), lg = Float64List(n), lb = Float64List(n);
    var mean = 0.0, chroma = 0.0, bright = 0.0;
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < columns; i++) {
        final x0 = i * w ~/ columns, y0 = j * h ~/ rows;
        final x1 = math.max(x0 + 1, (i + 1) * w ~/ columns);
        final y1 = math.max(y0 + 1, (j + 1) * h ~/ rows);
        var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
        for (var y = y0; y < y1 && y < h; y++) {
          for (var x = x0; x < x1 && x < w; x++) {
            final p = (y * w + x) * 4;
            final o = rgba[p + 3] / 255;
            r += lin(rgba[p]) * o;
            g += lin(rgba[p + 1]) * o;
            b += lin(rgba[p + 2]) * o;
            a += 1;
          }
        }
        a = math.max(a, 1);
        r /= a;
        g /= a;
        b /= a;
        final top = math.max(r, math.max(g, b));
        bright += top;
        chroma += top - math.min(r, math.min(g, b));
        final l = .2126 * r + .7152 * g + .0722 * b;
        const s = 1.75;
        final k = j * columns + i;
        lr[k] = math.max(0, l + (r - l) * s);
        lg[k] = math.max(0, l + (g - l) * s);
        lb[k] = math.max(0, l + (b - l) * s);
        mean += l / n;
      }
    }
    // A film without colour would only wash the page grey: its light is
    // quieter, the room stays near black.
    final colour = chroma / math.max(bright, 1e-6);
    final k0 = ((colour - .1) / .4).clamp(0.0, 1.0);
    final vivid = k0 * k0 * (3 - 2 * k0);
    final strength = greyStrength + (1 - greyStrength) * vivid;
    final reach = greyReach + (colourReach - greyReach) * vivid;
    // The eye gets used to a dark film: its light is lifted part of the way.
    final exposure = strength * .16 / math.pow(math.max(mean, .004), .62);

    final out = Uint8List(width * height * 4);
    // Height of the screen in its widths. A phone's picture is about as tall
    // as wide; its room is measured as if it were wider, or the light would
    // not reach the page below it.
    final th = 1 / math.max(aspect, 1.5);
    // How far the screen stands off the wall: lamps closer than this melt
    // together, so no lamp is ever seen as a spot.
    const off = .12;
    for (var y = 0; y < height; y++) {
      final v = area.top + (y + .5) / height * area.height;
      for (var x = 0; x < width; x++) {
        final u = area.left + (x + .5) / width * area.width;
        var r = 0.0, g = 0.0, b = 0.0;
        for (var j = 0; j < rows; j++) {
          final py = (j + .5) / rows;
          // Below the screen lies the floor: it runs away from the eye, so
          // the light reaches further down than across.
          final below = math.max(0.0, v - 1);
          final dy = (v - py - below * .2) * th;
          for (var i = 0; i < columns; i++) {
            final dx = u - (i + .5) / columns;
            final d2 = dx * dx * .8 + dy * dy + off * off;
            // A little steeper than the inverse cube: d ^ -3.5.
            final root = math.sqrt(d2);
            final k = 1 / (d2 * root * math.sqrt(root));
            final c = j * columns + i;
            r += lr[c] * k;
            g += lg[c] * k;
            b += lb[c] * k;
          }
        }
        // Gone well before the end of the field: light has no edge.
        double ease(double t) {
          final c = t.clamp(0.0, 1.0);
          return c * c * (3 - 2 * c);
        }

        final fade =
            ease((reach - v) / (reach - .4)) * ease((v - area.top) / .8);
        const norm = 1 / 26000;
        final e = exposure * norm * fade;
        r = 1 - math.exp(-r * e);
        g = 1 - math.exp(-g * e);
        b = 1 - math.exp(-b * e);
        // A soft ceiling on the luminance.
        final l = .2126 * r + .7152 * g + .0722 * b;
        if (l > 1e-6) {
          final m = ceiling * (1 - math.exp(-l / ceiling)) / l;
          r *= m;
          g *= m;
          b *= m;
        }
        int store(double linear) {
          final s = math.pow(linear, 1 / 2.2).toDouble();
          return (math.sqrt((s / scale).clamp(0.0, 1.0)) * 255).round();
        }

        final p = (y * width + x) * 4;
        out[p] = store(r);
        out[p + 1] = store(g);
        out[p + 2] = store(b);
        out[p + 3] = 255;
      }
    }
    return out;
  }

  static Uint8List _isolate((Uint8List, int, int, double, double) a) =>
      compute(a.$1, a.$2, a.$3, a.$4, a.$5);

  static final _done = LinkedHashMap<_FieldKey, PaRoomField>();
  static final _pending = <_FieldKey, Future<PaRoomField?>>{};

  /// At most this many fields are remembered (17 KB each).
  static const int cacheSize = 48;

  /// Works the light out on the calling isolate: tests that render frames.
  static bool synchronous = false;

  static _FieldKey _key(Object key, double aspect, double ceiling) =>
      (key, (aspect * 8).round(), ceiling);

  /// The field of [key] on a screen of [aspect] under [ceiling] when it is
  /// known already.
  static PaRoomField? peek(Object key, double aspect, double ceiling) =>
      _done[_key(key, aspect, ceiling)];

  /// The light of [image] on a screen of [aspect], once per [key]; null
  /// when the picture cannot be read.
  static Future<PaRoomField?> load(
    Object key,
    ImageProvider image,
    double aspect,
    double ceiling,
  ) =>
      _once(key, aspect, ceiling, () => _pixels(image));

  /// The light of a screen showing one [colour] (drawn art without a file).
  static Future<PaRoomField?> solid(
          Color colour, double aspect, double ceiling) =>
      _once(
        colour,
        aspect,
        ceiling,
        () => Future.value((
          Uint8List.fromList([
            for (final v in [colour.r, colour.g, colour.b, 1.0])
              (v * 255).round(),
          ]),
          1,
          1,
        )),
      );

  /// The light of a small lamp of one [colour] standing in the middle of its
  /// screen (DSN-054: the glass moon, a person's disc): round, brightest at
  /// the lamp and gone a little beyond the screen. A screen of one colour
  /// ([solid]) lights a page as a wide wall does, with a flat top.
  static Future<PaRoomField?> lamp(
          Color colour, double aspect, double ceiling) =>
      _once(
        ('lamp', colour),
        aspect,
        ceiling,
        null,
        (aspect, ceiling) => _lampOf(colour, aspect, ceiling),
      );

  /// [lamp] when it is known already.
  static PaRoomField? peekLamp(Color colour, double aspect, double ceiling) =>
      peek(('lamp', colour), aspect, ceiling);

  static Uint8List _lampOf(Color colour, double aspect, double ceiling) {
    double lin(double v) => math.pow(v, 2.2).toDouble();
    var (r, g, b) = (lin(colour.r), lin(colour.g), lin(colour.b));
    final l = math.max(.2126 * r + .7152 * g + .0722 * b, 1e-4);
    final peak = ceiling * .95 / l;
    (r, g, b) = (r * peak, g * peak, b * peak);
    final reach = 1.2 * math.min(1, aspect);
    final out = Uint8List(width * height * 4);
    int store(double linear) {
      final s = math.pow(math.min(linear, 1), 1 / 2.2).toDouble();
      return (math.sqrt((s / scale).clamp(0.0, 1.0)) * 255).round();
    }

    for (var y = 0; y < height; y++) {
      final dy = area.top + (y + .5) / height * area.height - .5;
      for (var x = 0; x < width; x++) {
        final dx = (area.left + (x + .5) / width * area.width - .5) * aspect;
        final d = math.sqrt(dx * dx + dy * dy);
        final t = (1 - d / reach).clamp(0.0, 1.0);
        final near = d / .46;
        final k = t * t * (3 - 2 * t) / math.pow(1 + near * near, 1.15);
        final p = (y * width + x) * 4;
        out[p] = store(r * k);
        out[p + 1] = store(g * k);
        out[p + 2] = store(b * k);
        out[p + 3] = 255;
      }
    }
    return out;
  }

  static Future<PaRoomField?> _once(
    Object key,
    double aspect,
    double ceiling,
    Future<(Uint8List, int, int)?> Function()? pixels, [
    Uint8List Function(double aspect, double ceiling)? field,
  ]) {
    final k = _key(key, aspect, ceiling);
    final known = _done[k];
    if (known != null) return Future.value(known);
    return _pending[k] ??= _work(k, pixels, field);
  }

  /// Null when anything goes wrong on the way: a page without a light is a
  /// page all the same, and the picture may be asked for again later.
  static Future<PaRoomField?> _work(
    _FieldKey k,
    Future<(Uint8List, int, int)?> Function()? pixels,
    Uint8List Function(double aspect, double ceiling)? field,
  ) async {
    try {
      final f = field != null
          ? await _imageOf(field(k.$2 / 8, k.$3))
          : await _load(pixels!(), k.$2 / 8, k.$3);
      if (f == null) return null;
      _done[k] = f;
      while (_done.length > cacheSize) {
        // Not disposed: a page may still draw it; the collector frees it.
        _done.remove(_done.keys.first);
      }
      return f;
    } on Object catch (e) {
      debugPrint('room light: not worked out ($e)');
      return null;
    } finally {
      // The entry itself is this future: nothing to wait for.
      _pending.remove(k)?.ignore();
    }
  }

  /// Pictures being worked out now (tests wait for them).
  @visibleForTesting
  static int get pending => _pending.length;

  /// Forgets everything (tests).
  @visibleForTesting
  static void clear() {
    _done.clear();
    _pending.clear();
    PaArtGlare._done.clear();
  }

  static Future<PaRoomField?> _load(
    Future<(Uint8List, int, int)?> source,
    double aspect,
    double ceiling,
  ) async {
    final pixels = await source;
    if (pixels == null) return null;
    final (bytes, w, h) = pixels;
    final args = (bytes, w, h, aspect, ceiling);
    final field =
        synchronous ? _isolate(args) : await foundationCompute(_isolate, args);
    return _imageOf(field);
  }

  static Future<PaRoomField> _imageOf(Uint8List field) async {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      field,
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return PaRoomField._(await done.future, _meanOf(field));
  }

  /// The colour just under the middle of the screen, as bright as it gets.
  static Color _meanOf(Uint8List f) {
    final row = ((1.1 - area.top) / area.height * height).round();
    var r = 0.0, g = 0.0, b = 0.0;
    for (var x = width ~/ 3; x < width * 2 ~/ 3; x++) {
      final p = (row * width + x) * 4;
      double v(int i) => math.pow(f[p + i] / 255, 2).toDouble();
      r += v(0);
      g += v(1);
      b += v(2);
    }
    final top = math.max(r, math.max(g, b));
    if (top <= 1e-6)
      return const Color.from(alpha: 0, red: 0, green: 0, blue: 0);
    return Color.from(alpha: 1, red: r / top, green: g / top, blue: b / top);
  }

  static Future<(Uint8List, int, int)?> _pixels(ImageProvider image) {
    final done = Completer<(Uint8List, int, int)?>();
    final stream = ResizeImage(
      image,
      width: 56,
      policy: ResizeImagePolicy.fit,
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) async {
        stream.removeListener(listener);
        final w = info.image.width, h = info.image.height;
        try {
          final data = await info.image.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          );
          done.complete(
            data == null || w == 0 || h == 0
                ? null
                : (
                    data.buffer.asUint8List(
                      data.offsetInBytes,
                      data.lengthInBytes,
                    ),
                    w,
                    h,
                  ),
          );
        } catch (_) {
          done.complete(null);
        } finally {
          info.dispose();
        }
      },
      onError: (Object _, StackTrace? __) {
        stream.removeListener(listener);
        if (!done.isCompleted) done.complete(null);
      },
    );
    stream.addListener(listener);
    return done.future;
  }
}

/// How bright a picture is where words stand on it: a shade under them needs
/// to be strong over a white picture only (DSN-053).
@immutable
class PaArtGlare {
  /// Brightness of the lower half of a picture, 0..1 (sRGB).
  const PaArtGlare({required this.start, required this.all, this.detail = 0});

  /// Nothing is known of the picture: as if it were white.
  static const unknown = PaArtGlare(start: 1, all: 1);

  /// In its first half across.
  final double start;

  /// Across the whole picture.
  final double all;

  /// How busy its first half across is: the mean step of brightness between
  /// neighbouring points of a small copy. Fog has none, a crowd about .1.
  final double detail;

  /// Of [rgba] (straight, 8 bits) of [w] × [h] pixels: the brightest of its
  /// cells, each a mean, so one spark does not count.
  static PaArtGlare of(Uint8List rgba, int w, int h) {
    const columns = 9, rows = 6;
    var start = 0.0, all = 0.0;
    for (var j = rows ~/ 2; j < rows; j++) {
      for (var i = 0; i < columns; i++) {
        final x0 = i * w ~/ columns, y0 = j * h ~/ rows;
        final x1 = math.max(x0 + 1, (i + 1) * w ~/ columns);
        final y1 = math.max(y0 + 1, (j + 1) * h ~/ rows);
        var sum = 0.0, n = 0;
        for (var y = y0; y < y1 && y < h; y++) {
          for (var x = x0; x < x1 && x < w; x++) {
            final p = (y * w + x) * 4;
            sum +=
                (.2126 * rgba[p] + .7152 * rgba[p + 1] + .0722 * rgba[p + 2]) /
                    255;
            n++;
          }
        }
        final v = n == 0 ? 0.0 : sum / n;
        all = math.max(all, v);
        if (i < columns * .55) start = math.max(start, v);
      }
    }
    double lum(int x, int y) {
      final p = (y * w + x) * 4;
      return (.2126 * rgba[p] + .7152 * rgba[p + 1] + .0722 * rgba[p + 2]) /
          255;
    }

    var steps = 0.0, n = 0;
    for (var y = h ~/ 3; y < h - 1; y++) {
      for (var x = 0; x < w * .55 && x < w - 1; x++) {
        final v = lum(x, y);
        steps += (lum(x + 1, y) - v).abs() + (lum(x, y + 1) - v).abs();
        n += 2;
      }
    }
    return PaArtGlare(start: start, all: all, detail: n == 0 ? 0 : steps / n);
  }

  static final _done = LinkedHashMap<Object, PaArtGlare>();

  /// The measure of [key] when it is known already.
  static PaArtGlare? peek(Object key) => _done[key];

  /// Measures [image] once per [key]; [unknown] when it cannot be read. The
  /// picture is the small one the light of the room is worked out from.
  static Future<PaArtGlare> load(Object key, ImageProvider image) async {
    final known = _done[key];
    if (known != null) return known;
    final pixels = await PaRoomField._pixels(image);
    if (pixels == null) return unknown;
    final (bytes, w, h) = pixels;
    final measured = of(bytes, w, h);
    _done[key] = measured;
    while (_done.length > PaRoomField.cacheSize) {
      _done.remove(_done.keys.first);
    }
    return measured;
  }
}

/// `compute` of foundation under a name that does not clash with
/// [PaRoomField.compute].
const foundationCompute = compute;

/// One light in the room: the field and where its screen stands.
@immutable
class PaRoomLamp {
  /// A lamp of [field] on a screen standing in [screen] at [gain].
  const PaRoomLamp({required this.field, required this.screen, this.gain = 1});

  /// The light.
  final PaRoomField field;

  /// The screen, in the coordinates of the painted box.
  final Rect screen;

  /// How strong, 0..1.
  final double gain;

  /// The same light at [gain] × [by].
  PaRoomLamp dimmed(double by) =>
      PaRoomLamp(field: field, screen: screen, gain: gain * by);

  @override
  bool operator ==(Object other) =>
      other is PaRoomLamp &&
      identical(other.field, field) &&
      other.screen == screen &&
      other.gain == gain;

  @override
  int get hashCode => Object.hash(identityHashCode(field), screen, gain);
}

/// The shader of the room, loaded once for the app. Without it the light is
/// drawn as a plain picture (no noise): the same look, a little coarser.
abstract final class PaRoomShader {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// Loads the shader, and that of [PaGlowBrush]; safe to call more than once.
  static Future<void> preload() =>
      _loading ??= Future.wait([_load(), PaGlowBrush.preload()]);

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(
        'packages/pa_design/shaders/room_light.frag',
      );
    } on Object catch (e) {
      debugPrint('room light: shader not loaded ($e)');
    }
  }

  /// Whether the shader is there.
  static bool get available => _program != null;
}

/// The shader of one painted box, kept from frame to frame: while the page
/// scrolls its light is drawn in every one of them.
class PaRoomBrush {
  ui.FragmentShader? _shader;

  ui.FragmentShader? _take() =>
      _shader ??= PaRoomShader._program?.fragmentShader();

  /// Frees it.
  void dispose() {
    _shader?.dispose();
    _shader = null;
  }
}

/// Paints the page colour [base] with the light of at most two lamps (the
/// one going out and the one coming up).
class PaRoomLightPainter extends CustomPainter {
  /// The page [base] lit by [from] and [to].
  const PaRoomLightPainter({
    required this.base,
    this.from,
    this.to,
    this.offset = Offset.zero,
    this.grain = 1,
    required this.brush,
  });

  /// The shader, owned by whoever draws.
  final PaRoomBrush brush;

  /// Page colour.
  final Color base;

  /// The light going out.
  final PaRoomLamp? from;

  /// The light coming up.
  final PaRoomLamp? to;

  /// Where the painted box stands in the room: every page of the window
  /// shows its part of the same light.
  final Offset offset;

  /// Noise in 8-bit steps.
  final double grain;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final box = Offset.zero & size;
    final lamps = [
      for (final l in [from, to])
        if (l != null && l.gain > 0) l,
    ];
    if (lamps.isEmpty) {
      canvas.drawRect(box, Paint()..color = base);
      return;
    }
    final shader = brush._take();
    if (shader != null) {
      final a = lamps.first;
      final b = lamps.length > 1 ? lamps[1] : null;
      var i = 0;
      void f(double v) => shader.setFloat(i++, v);
      void rect(Rect r) {
        f(r.left);
        f(r.top);
        f(r.width);
        f(r.height);
      }

      final ra = PaRoomField.place(a.screen.shift(-offset));
      rect(ra);
      rect(b == null ? ra : PaRoomField.place(b.screen.shift(-offset)));
      f(base.r);
      f(base.g);
      f(base.b);
      f(a.gain);
      f(b?.gain ?? 0);
      f(PaRoomField.scale);
      f(grain);
      shader
        ..setImageSampler(0, a.field.image, filterQuality: FilterQuality.low)
        ..setImageSampler(
          1,
          (b ?? a).field.image,
          filterQuality: FilterQuality.low,
        );
      canvas.drawRect(box, Paint()..shader = shader);
      return;
    }
    canvas
      ..drawRect(box, Paint()..color = base)
      ..save()
      ..clipRect(box)
      // A layer of its own holds no less than black, so the light can only
      // add to the page: without it the dark ends of the field took the page
      // down to pure black and left a line where they stop.
      ..saveLayer(box, Paint()..blendMode = BlendMode.plus);
    for (final l in lamps) {
      final src = Rect.fromLTWH(
        0,
        0,
        PaRoomField.width.toDouble(),
        PaRoomField.height.toDouble(),
      );
      // Square roots drawn as they are would be far too bright: the picture
      // is multiplied down to about the same strength.
      canvas.drawImageRect(
        l.field.image,
        src,
        PaRoomField.place(l.screen.shift(-offset)),
        Paint()
          ..filterQuality = FilterQuality.medium
          ..blendMode = BlendMode.plus
          ..colorFilter = ColorFilter.matrix(_down(l.gain * .28)),
      );
    }
    canvas
      ..restore()
      ..restore();
  }

  static List<double> _down(double k) => <double>[
        k, 0, 0, 0, -10 * k, //
        0, k, 0, 0, -10 * k, //
        0, 0, k, 0, -10 * k, //
        0, 0, 0, 1, 0, //
      ];

  @override
  bool shouldRepaint(PaRoomLightPainter old) =>
      old.base != base ||
      old.from != from ||
      old.to != to ||
      old.offset != offset ||
      old.grain != grain;
}
