// SPDX-License-Identifier: MPL-2.0
//
// DSN-053: the film is the lamp of the player too. On a phone held upright
// its own picture, blurred, lights the empty bands above and below it while
// the controls are there, and it is dark again when they go.
//
// Cost: one blurred copy of the frame, only while the controls are visible,
// only where there are bands, never on a weak device.

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' hide PaTokens;

import '../engine/player_engine.dart';
import '../ui/tokens.dart';

/// The light of the picture in the bands round it.
class OsdAmbientBands extends StatelessWidget {
  const OsdAmbientBands({
    super.key,
    required this.engine,
    required this.presence,
  });

  final PlayerEngine engine;
  final Animation<double> presence;

  /// Bands thinner than this share of the window stay black.
  static const least = .06;

  @override
  Widget build(BuildContext context) {
    final engine = this.engine;
    if (engine is! AmbientVideoEngine ||
        PaAmbientLight.modeOf(context) == PaAmbientMode.off ||
        PaGlassSettings.modeOf(context) == PaGlassMode.opaque) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: Listenable.merge([presence, engine.state]),
        builder: (context, _) {
          final v = presence.value.clamp(0.0, 1.0);
          final s = engine.state.value;
          final w = s.videoWidth ?? 0, h = s.videoHeight ?? 0;
          if (v <= 0 || w <= 0 || h <= 0) return const SizedBox.shrink();
          return LayoutBuilder(
            builder: (context, box) {
              final size = box.biggest;
              final fitted = applyBoxFit(
                BoxFit.contain,
                Size(w.toDouble(), h.toDouble()),
                size,
              ).destination;
              final picture = Alignment.center.inscribe(
                fitted,
                Offset.zero & size,
              );
              final gap = picture.top > picture.left
                  ? picture.top / size.height
                  : picture.left / size.width;
              if (gap < least) return const SizedBox.shrink();
              final copy = (engine as AmbientVideoEngine).buildAmbient(context);
              if (copy == null) return const SizedBox.shrink();
              final upright = picture.top > picture.left;
              final blur = size.shortestSide * .11;
              return ClipPath(
                clipper: _Bands(picture),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Mirrored at the edge of the picture: what is near it
                    // stays near, as on a wall beside a screen.
                    ImageFiltered(
                      imageFilter: PaGlass.ambientFilter(blur),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          for (final side in [-1, 1])
                            Positioned.fromRect(
                              rect:
                                  Rect.fromLTRB(
                                    // Past the window: the blur has no dark sides.
                                    picture.left - (upright ? blur * 2 : 0),
                                    picture.top - (upright ? 0 : blur * 2),
                                    picture.right + (upright ? blur * 2 : 0),
                                    picture.bottom + (upright ? 0 : blur * 2),
                                  ).shift(
                                    upright
                                        ? Offset(0, side * picture.height)
                                        : Offset(side * picture.width, 0),
                                  ),
                              child: Transform.flip(
                                flipX: !upright,
                                flipY: upright,
                                child: copy,
                              ),
                            ),
                        ],
                      ),
                    ),
                    CustomPaint(painter: _Falloff(picture, v, upright)),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Everything but the picture.
class _Bands extends CustomClipper<Path> {
  const _Bands(this.picture);

  final Rect picture;

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addRect(picture);

  @override
  bool shouldReclip(_Bands old) => old.picture != picture;
}

/// The light dies away from the picture, and all of it with the controls.
class _Falloff extends CustomPainter {
  const _Falloff(this.picture, this.presence, this.upright);

  final Rect picture;
  final double presence;
  final bool upright;

  @override
  void paint(Canvas canvas, Size size) {
    final black = PaTokens.videoBlack;
    double dark(double k) => 1 - (1 - k) * presence;
    final colours = [
      black.withValues(alpha: dark(1)),
      black.withValues(alpha: dark(.86)),
      black.withValues(alpha: dark(.52)),
      black.withValues(alpha: dark(.22)),
    ];
    const stops = [0.0, .3, .68, 1.0];
    final before = upright
        ? Rect.fromLTRB(0, 0, size.width, picture.top)
        : Rect.fromLTRB(0, 0, picture.left, size.height);
    final after = upright
        ? Rect.fromLTRB(0, picture.bottom, size.width, size.height)
        : Rect.fromLTRB(picture.right, 0, size.width, size.height);
    final far = upright ? Alignment.topCenter : Alignment.centerLeft;
    canvas
      ..drawRect(
        before.inflate(.5),
        Paint()
          ..shader = LinearGradient(
            begin: far,
            end: -far,
            colors: colours,
            stops: stops,
          ).createShader(before),
      )
      ..drawRect(
        after.inflate(.5),
        Paint()
          ..shader = LinearGradient(
            begin: -far,
            end: far,
            colors: colours,
            stops: stops,
          ).createShader(after),
      );
  }

  @override
  bool shouldRepaint(_Falloff old) =>
      old.picture != picture ||
      old.presence != presence ||
      old.upright != upright;
}
