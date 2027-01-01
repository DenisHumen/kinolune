// SPDX-FileCopyrightText: 2026 Kinolune contributors
// SPDX-License-Identifier: MPL-2.0

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// The light of one card on a TV over the page that is painted already
/// (DSN-062): the walls of the room and the floor under the card.
class PaGlowBrush {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// Loads the shader; safe to call more than once.
  static Future<void> preload() => _loading ??= _load();

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(
        'packages/pa_design/shaders/room_glow.frag',
      );
    } on Object catch (e) {
      debugPrint('room glow: shader not loaded ($e)');
    }
  }

  /// Whether the shader is there.
  static bool get available => _program != null;

  ui.FragmentShader? _shader;

  /// Frees it.
  void dispose() {
    _shader?.dispose();
    _shader = null;
  }

  /// Lays [map] over [box]: over all of [window] at [walls] and round the
  /// middle of [floor], fading to its edge, at [strength]. Without the shader
  /// the same light is drawn as plain pictures (no noise).
  void paint(
    Canvas canvas,
    Rect box, {
    required ui.Image map,
    required Rect window,
    required double walls,
    required Rect floor,
    required double strength,
    double grain = 1,
  }) {
    if (box.isEmpty || window.isEmpty || floor.isEmpty) return;
    if (walls <= 0 && strength <= 0) return;
    // Without walls only the floor itself is drawn.
    final where = walls > 0 ? box : box.intersect(floor);
    if (where.isEmpty) return;
    final shader = _shader ??= _program?.fragmentShader();
    if (shader == null) {
      _plain(canvas, where, map, window, walls, floor, strength);
      return;
    }
    var i = 0;
    void f(double v) => shader.setFloat(i++, v);
    for (final r in [window, floor]) {
      f(r.left);
      f(r.top);
      f(r.width);
      f(r.height);
    }
    f(walls);
    f(strength);
    f(grain);
    shader.setImageSampler(0, map, filterQuality: FilterQuality.low);
    canvas.drawRect(where, Paint()..shader = shader);
  }

  static void _plain(
    Canvas canvas,
    Rect box,
    ui.Image map,
    Rect window,
    double walls,
    Rect floor,
    double strength,
  ) {
    final black = Paint().color; // Only its strength counts here.
    final whole = Offset.zero & Size(map.width * 1.0, map.height * 1.0);
    canvas
      ..save()
      ..clipRect(box);
    if (walls > 0) {
      canvas.drawImageRect(
        map,
        whole,
        window,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..color = black.withValues(alpha: walls),
      );
    }
    if (strength > 0) {
      canvas
        ..saveLayer(floor, Paint()..color = black.withValues(alpha: strength))
        ..drawImageRect(
          map,
          whole,
          floor,
          Paint()..filterQuality = FilterQuality.medium,
        )
        ..translate(floor.center.dx, floor.center.dy)
        ..scale(1, floor.height / floor.width)
        ..drawRect(
          Rect.fromCenter(
            center: Offset.zero,
            width: floor.width,
            height: floor.width,
          ),
          Paint()
            ..blendMode = BlendMode.dstIn
            ..shader = ui.Gradient.radial(
              Offset.zero,
              floor.width / 2,
              [for (final a in _falls) black.withValues(alpha: a)],
              [for (var i = 0; i < _falls.length; i++) i / (_falls.length - 1)],
            ),
        )
        ..restore();
    }
    canvas.restore();
  }

  /// The fall of the shader, 1 - smoothstep, at every eighth.
  static const _falls = [1.0, .957, .844, .684, .5, .316, .156, .043, 0.0];
}
