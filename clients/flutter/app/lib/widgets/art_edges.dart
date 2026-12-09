// SPDX-License-Identifier: MPL-2.0
//
// DSN-040: the colours a wide hero continues a narrower picture with — the
// average colour of its outermost columns, row by row, on both sides, and
// an ambient colour from its palette. Measured once per picture on a small
// copy (64 px wide), in a background isolate, and cached for the session.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show compute, listEquals, visibleForTesting;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAccent;

/// Width of the copy the colours are measured on.
const kArtEdgesSampleWidth = 64;

/// Share of the picture's width averaged into an edge colour.
const kArtEdgeShare = .08;

/// Edge colours of a picture (DSN-040).
@immutable
class ArtEdges {
  /// [start] and [end] from top to bottom, of equal length.
  const ArtEdges({
    required this.start,
    required this.end,
    required this.ambient,
  });

  /// Colours of the left edge, row by row from the top.
  final List<Color> start;

  /// Colours of the right edge, row by row from the top.
  final List<Color> end;

  /// The picture's palette: its dominant colour (or its average for grey
  /// art), muted.
  final Color ambient;

  /// Measures [rgba] ([ui.ImageByteFormat.rawStraightRgba]) of a [width]
  /// × [height] picture. Pure: runs in an isolate.
  static ArtEdges measure(Uint8List rgba, int width, int height) {
    // The average of the opaque pixels (a transparent margin is not
    // black).
    var r = 0.0, g = 0.0, b = 0.0, opaque = 0;
    final pixels = width * height;
    for (var p = 0; p < pixels; p++) {
      if (rgba[p * 4 + 3] < 16) continue;
      r += rgba[p * 4];
      g += rgba[p * 4 + 1];
      b += rgba[p * 4 + 2];
      opaque++;
    }
    final mean = opaque == 0
        ? _rgb(0, 0, 0)
        : _rgb(r / opaque, g / opaque, b / opaque);
    final ambient = PaAccent.muted(PaAccent.dominant(rgba) ?? mean);
    final cols = math.max(1, (width * kArtEdgeShare).round());
    List<Color> side(bool left) {
      final out = <Color>[];
      for (var y = 0; y < height; y++) {
        var r = 0.0, g = 0.0, b = 0.0, n = 0;
        for (var k = 0; k < cols; k++) {
          final x = left ? k : width - 1 - k;
          final i = (y * width + x) * 4;
          if (rgba[i + 3] < 16) continue;
          r += rgba[i];
          g += rgba[i + 1];
          b += rgba[i + 2];
          n++;
        }
        out.add(n == 0 ? Colors.transparent : _rgb(r / n, g / n, b / n));
      }
      return _smooth(out, math.max(1, height ~/ 12), ambient);
    }

    return ArtEdges(start: side(true), end: side(false), ambient: ambient);
  }

  /// [c] averaged with its neighbours within [radius] rows (a soft
  /// vertical blur, so the extension carries no row seams). Transparent
  /// rows (a PNG's empty margin) are left out; where all are, [fallback].
  static List<Color> _smooth(List<Color> c, int radius, Color fallback) => [
    for (var i = 0; i < c.length; i++)
      () {
        var r = 0.0, g = 0.0, b = 0.0, n = 0;
        for (var k = i - radius; k <= i + radius; k++) {
          if (k < 0 || k >= c.length || c[k].a == 0) continue;
          r += c[k].r;
          g += c[k].g;
          b += c[k].b;
          n++;
        }
        return n == 0
            ? fallback
            : Color.from(alpha: 1, red: r / n, green: g / n, blue: b / n);
      }(),
  ];

  static Color _rgb(double r, double g, double b) => Color.from(
    alpha: 1,
    red: r.clamp(0, 255) / 255,
    green: g.clamp(0, 255) / 255,
    blue: b.clamp(0, 255) / 255,
  );

  @override
  bool operator ==(Object other) =>
      other is ArtEdges &&
      other.ambient == ambient &&
      listEquals(other.start, start) &&
      listEquals(other.end, end);

  @override
  int get hashCode =>
      Object.hash(ambient, Object.hashAll(start), Object.hashAll(end));
}

/// [ArtEdges] of pictures by key (their URL), computed once.
abstract final class ArtEdgesCache {
  static final _done = <String, ArtEdges>{};
  static final _pending = <String, Future<ArtEdges?>>{};

  /// At most this many pictures are remembered.
  static const int size = 64;

  /// The edges of [key] when already measured (null: not yet).
  static ArtEdges? peek(String key) => _done[key];

  /// Measures [image] (decoded small) under [key] once; later calls get
  /// the same result. A failed measure is not remembered: the next call
  /// tries again (a network hiccup does not leave the hero without its
  /// extension for the session).
  static Future<ArtEdges?> load(String key, ImageProvider image) {
    final known = _done[key];
    if (known != null) return Future.value(known);
    return _pending[key] ??= _measure(image).then((e) {
      _pending.remove(key);
      if (e == null) return null;
      _done[key] = e;
      while (_done.length > size) {
        _done.remove(_done.keys.first);
      }
      return e;
    });
  }

  /// Forgets everything (tests).
  @visibleForTesting
  static void clear() {
    _done.clear();
    _pending.clear();
  }

  static Future<ArtEdges?> _measure(ImageProvider image) {
    final done = Completer<ArtEdges?>();
    final stream = ResizeImage(
      image,
      width: kArtEdgesSampleWidth,
      policy: ResizeImagePolicy.fit,
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    void finish(ArtEdges? e) {
      if (!done.isCompleted) done.complete(e);
    }

    listener = ImageStreamListener(
      (info, _) async {
        stream.removeListener(listener);
        try {
          final img = info.image;
          final w = img.width, h = img.height;
          final ByteData? data;
          try {
            data = await img.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba,
            );
          } finally {
            info.dispose();
          }
          if (data == null || w == 0 || h == 0) return finish(null);
          final bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          finish(await compute(_measureIsolate, (bytes, w, h)));
        } catch (_) {
          finish(null);
        }
      },
      onError: (Object _, StackTrace? _) {
        stream.removeListener(listener);
        finish(null);
      },
    );
    stream.addListener(listener);
    return done.future;
  }
}

ArtEdges _measureIsolate((Uint8List, int, int) a) =>
    ArtEdges.measure(a.$1, a.$2, a.$3);
