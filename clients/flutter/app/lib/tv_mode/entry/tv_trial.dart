// SPDX-License-Identifier: MPL-2.0
//
// The trial scene (DSN-062, docs/design/tv-mode.md 4.1): what the TV mode
// costs at its dearest, a capsule and a panel of glass over a picture that
// moves, drawn under the curtain the first time the mode opens on a screen.
// TvQuality times its frames. Nobody sees it.

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../parts/tv_parts.dart';
import '../tv_mode.dart' show TvModeScale;

class TvTrialScene extends StatefulWidget {
  const TvTrialScene({super.key, this.picture});

  /// Any picture; null: only colours move.
  final ui.Image? picture;

  @override
  State<TvTrialScene> createState() => _TvTrialSceneState();
}

class _TvTrialSceneState extends State<TvTrialScene>
    with SingleTickerProviderStateMixin {
  // A frame for every beat of the screen is the point, also with «Reduce
  // motion»: nothing of it is on the screen.
  late final _beat = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
    animationBehavior: AnimationBehavior.preserve,
  )..repeat();

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: IgnorePointer(
      child: TvModeScale(
        enabled: true,
        child: Stack(
          fit: StackFit.expand,
          textDirection: TextDirection.ltr,
          children: [
            CustomPaint(painter: _Moving(_beat, widget.picture)),
            Positioned(
              left: tvPx(480),
              top: tvPx(60),
              width: tvPx(960),
              height: tvPx(72),
              child: const TvGlass(
                place: TvGlassPlace.bar,
                child: SizedBox.expand(),
              ),
            ),
            Positioned(
              left: tvPx(80),
              right: tvPx(80),
              bottom: tvPx(60),
              height: tvPx(420),
              child: const TvGlass(
                place: TvGlassPlace.panel,
                child: SizedBox.expand(),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Moving extends CustomPainter {
  _Moving(this.beat, this.picture) : super(repaint: beat);

  final Animation<double> beat;
  final ui.Image? picture;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    final by = size.width * .1 * beat.value;
    if (picture case final image?) {
      canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width * 1.0, image.height * 1.0),
        box.inflate(size.width * .1).translate(by, 0),
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
    // The light of two lamps over it.
    for (final x in [.25, .75]) {
      canvas.drawRect(
        box,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset(size.width * x + by, size.height * .6),
            size.width * .5,
            [
              TvColours.text.withValues(alpha: .3),
              TvColours.room.withValues(alpha: 0),
            ],
          ),
      );
    }
  }

  @override
  bool shouldRepaint(_Moving old) => old.picture != picture;
}
