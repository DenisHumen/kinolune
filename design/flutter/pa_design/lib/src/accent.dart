// SPDX-License-Identifier: MPL-2.0
//
// Dynamic accent (DSN-012, ref 01 §4.6, docs/design/palette-v2.md): the
// dominant colour of a poster or a frame, made readable on the surface it
// will sit on (WCAG contrast), with a matching colour for text on it.
//
// Nothing here knows hex values: black and white come from the tokens, the
// rest is derived from the art. Without art (or with grey art) the accent of
// the theme stays.

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'tokens.g.dart';

/// WCAG 2.x contrast.
abstract final class PaContrast {
  /// WCAG AA for normal text.
  static const double text = 4.5;

  /// WCAG AA for large text and UI components (focus rings, progress).
  static const double ui = 3;

  /// Contrast ratio of [a] and [b], from 1 to 21 (alpha is ignored).
  static double ratio(Color a, Color b) {
    final la = a.withAlpha(255).computeLuminance();
    final lb = b.withAlpha(255).computeLuminance();
    final hi = math.max(la, lb), lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }
}

/// An accent and the colour of text on it.
@immutable
class PaAccentColors {
  /// [accent] with [onAccent] for text and icons on it.
  const PaAccentColors({required this.accent, required this.onAccent});

  /// The accent: buttons, progress, focus.
  final Color accent;

  /// Text and icons on [accent] (≥ 4.5:1 whenever the accent allows it).
  final Color onAccent;

  @override
  bool operator ==(Object other) =>
      other is PaAccentColors &&
      other.accent == accent &&
      other.onAccent == onAccent;

  @override
  int get hashCode => Object.hash(accent, onAccent);

  @override
  String toString() => 'PaAccentColors($accent, on: $onAccent)';
}

/// Dominant colour of art and WCAG-safe accents.
abstract final class PaAccent {
  /// Pixels sampled at most from an image (a 64×64 grid).
  static const int maxSamples = 4096;

  /// Below this HSL saturation a pixel counts as grey.
  static const double minSaturation = 0.2;

  /// Pixels darker or lighter than this (HSL lightness) are not a colour.
  static const double minLightness = 0.1, maxLightness = 0.92;

  /// Share of coloured pixels below which the art has no dominant colour.
  static const double minColourShare = 0.03;

  /// Dominant colour of an image given as straight RGBA bytes
  /// ([ui.ImageByteFormat.rawStraightRgba]), or null when it is grey,
  /// black, white or transparent.
  ///
  /// Hues are grouped by 15°; the group with the most «colour»
  /// (saturation × closeness to mid lightness) wins and its pixels are
  /// averaged. Large dull areas therefore lose to a smaller vivid one only
  /// when they are much smaller, as the eye sees it.
  static Color? dominant(Uint8List rgba) {
    final pixels = rgba.length ~/ 4;
    if (pixels == 0) return null;
    final stride = math.max(1, (pixels / maxSamples).ceil());
    const bins = 24;
    final weight = List<double>.filled(bins, 0);
    final r = List<double>.filled(bins, 0);
    final g = List<double>.filled(bins, 0);
    final b = List<double>.filled(bins, 0);
    var samples = 0, coloured = 0;
    for (var p = 0; p < pixels; p += stride) {
      final i = p * 4;
      if (rgba[i + 3] < 128) continue;
      samples++;
      final c = _rgb(
          rgba[i].toDouble(), rgba[i + 1].toDouble(), rgba[i + 2].toDouble());
      final hsl = HSLColor.fromColor(c);
      if (hsl.saturation < minSaturation ||
          hsl.lightness < minLightness ||
          hsl.lightness > maxLightness) {
        continue;
      }
      coloured++;
      final w = hsl.saturation * (1 - (2 * hsl.lightness - 1).abs());
      final bin = (hsl.hue / (360 / bins)).floor() % bins;
      weight[bin] += w;
      r[bin] += rgba[i] * w;
      g[bin] += rgba[i + 1] * w;
      b[bin] += rgba[i + 2] * w;
    }
    if (samples == 0 || coloured < samples * minColourShare) return null;
    var best = 0;
    for (var i = 1; i < bins; i++) {
      if (weight[i] > weight[best]) best = i;
    }
    final w = weight[best];
    if (w <= 0) return null;
    return _rgb(r[best] / w, g[best] / w, b[best] / w);
  }

  /// An opaque colour from 0…255 channels, rounded to 8 bits.
  static Color _rgb(double r, double g, double b) => Color.from(
        alpha: 1,
        red: r.round().clamp(0, 255) / 255,
        green: g.round().clamp(0, 255) / 255,
        blue: b.round().clamp(0, 255) / 255,
      );

  /// Dominant colour of [image] (see [dominant]).
  static Future<Color?> fromImage(ui.Image image) async {
    final data =
        await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    if (data == null) return null;
    return dominant(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  }

  /// Dominant colour of [provider], decoded at [size]×[size] px (cheap; the
  /// art is only sampled). Null when the image fails to load or has no
  /// colour.
  static Future<Color?> fromProvider(
    ImageProvider provider, {
    int size = 48,
  }) {
    final done = Completer<Color?>();
    final stream = ResizeImage(provider, width: size, height: size)
        .resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        fromImage(info.image).then((c) {
          info.dispose();
          if (!done.isCompleted) done.complete(c);
        }, onError: (Object _) {
          info.dispose();
          if (!done.isCompleted) done.complete(null);
        });
      },
      onError: (Object _, StackTrace? __) {
        stream.removeListener(listener);
        if (!done.isCompleted) done.complete(null);
      },
    );
    stream.addListener(listener);
    return done.future;
  }

  /// [colour] with its lightness moved just enough to reach [minContrast]
  /// against [background]: lighter on a dark surface, darker on a light
  /// one. Hue and saturation stay; a colour that already passes is returned
  /// unchanged (opaque).
  static Color ensureContrast(
    Color colour,
    Color background, {
    double minContrast = PaContrast.text,
  }) {
    final c = colour.withAlpha(255);
    if (PaContrast.ratio(c, background) >= minContrast) return c;
    final dark = background.withAlpha(255).computeLuminance() < 0.18;
    final hsl = HSLColor.fromColor(c);
    // Binary search on lightness between the colour and the far end.
    var lo = hsl.lightness, hi = dark ? 1.0 : 0.0;
    if (PaContrast.ratio(hsl.withLightness(hi).toColor(), background) <
        minContrast) {
      return hsl.withLightness(hi).toColor();
    }
    for (var i = 0; i < 16; i++) {
      final mid = (lo + hi) / 2;
      if (PaContrast.ratio(hsl.withLightness(mid).toColor(), background) >=
          minContrast) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return hsl.withLightness(hi).toColor();
  }

  /// Light ([PaTokens.textOnAccent]) or dark ([PaTokens.bgSunken]) text on
  /// [accent], whichever contrasts more.
  static Color onColour(Color accent) {
    const light = PaTokens.textOnAccent, dark = PaTokens.bgSunken;
    return PaContrast.ratio(light, accent) >= PaContrast.ratio(dark, accent)
        ? light
        : dark;
  }

  /// [colour] with saturation scaled by [saturation] and lightness capped
  /// at [maxLightness]: art colours for backgrounds and ambient light,
  /// «приглушённые» as palette-v2 asks.
  static Color muted(
    Color colour, {
    double saturation = 0.6,
    double maxLightness = 0.45,
  }) {
    final hsl = HSLColor.fromColor(colour.withAlpha(255));
    return hsl
        .withSaturation((hsl.saturation * saturation).clamp(0, 1))
        .withLightness(math.min(hsl.lightness, maxLightness))
        .toColor();
  }

  /// The accent for [seed] on [background]: [ensureContrast] with
  /// [PaContrast.text] and the matching [onColour].
  static PaAccentColors resolve(Color seed, Color background) {
    final accent = ensureContrast(seed, background);
    return PaAccentColors(accent: accent, onAccent: onColour(accent));
  }
}

/// A dynamic accent for the subtree, from art or another source.
///
/// Widgets ask [PaDynamicAccent.of] with the theme accent as the fallback;
/// without a seed (no art, grey art) the fallback is used.
class PaDynamicAccent extends InheritedWidget {
  /// Provides the accent derived from [seed] on [background].
  PaDynamicAccent({
    super.key,
    required Color? seed,
    required this.background,
    required super.child,
  }) : colors = seed == null ? null : PaAccent.resolve(seed, background);

  /// The resolved accent, or null (no seed).
  final PaAccentColors? colors;

  /// The surface the accent is checked against.
  final Color background;

  /// The closest dynamic accent, or null.
  static PaAccentColors? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaDynamicAccent>()?.colors;

  /// The dynamic accent, or [fallback] with its [PaAccent.onColour].
  static PaAccentColors of(BuildContext context, {required Color fallback}) =>
      maybeOf(context) ??
      PaAccentColors(accent: fallback, onAccent: PaAccent.onColour(fallback));

  @override
  bool updateShouldNotify(PaDynamicAccent oldWidget) =>
      colors != oldWidget.colors || background != oldWidget.background;
}

/// Extracts the dominant colour of [image] and provides it to [child] as a
/// [PaDynamicAccent] (checked against [background]).
///
/// The colour of each image is computed once and cached (by provider) for
/// the session. Until it is known — and for grey art — there is no dynamic
/// accent, so [child] uses the theme accent.
class PaArtAccent extends StatefulWidget {
  /// The accent of [image] for [child].
  const PaArtAccent({
    super.key,
    required this.image,
    required this.background,
    required this.child,
  });

  /// The poster, cover or frame; null — no dynamic accent.
  final ImageProvider? image;

  /// The surface the accent will sit on.
  final Color background;

  /// The subtree.
  final Widget child;

  /// Colours already computed, by provider (null = the art has none).
  static final _cache = LinkedHashMap<ImageProvider, Color?>();

  /// At most this many art colours are remembered.
  static const int cacheSize = 200;

  /// Forgets the computed colours (tests).
  @visibleForTesting
  static void clearCache() => _cache.clear();

  @override
  State<PaArtAccent> createState() => _PaArtAccentState();
}

class _PaArtAccentState extends State<PaArtAccent> {
  Color? _seed;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PaArtAccent old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image) _load();
  }

  void _load() {
    final image = widget.image;
    if (image == null) {
      _seed = null;
      return;
    }
    if (PaArtAccent._cache.containsKey(image)) {
      _seed = PaArtAccent._cache[image];
      return;
    }
    PaAccent.fromProvider(image).then((c) {
      PaArtAccent._cache[image] = c;
      while (PaArtAccent._cache.length > PaArtAccent.cacheSize) {
        PaArtAccent._cache.remove(PaArtAccent._cache.keys.first);
      }
      if (mounted && widget.image == image) setState(() => _seed = c);
    });
  }

  @override
  Widget build(BuildContext context) => PaDynamicAccent(
        seed: _seed,
        background: widget.background,
        child: widget.child,
      );
}
