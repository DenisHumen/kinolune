// SPDX-License-Identifier: MPL-2.0
//
// The four things every screen of the TV mode is made of (DSN-061,
// docs/design/tv-mode.md 1 and 4), over the parts of «Glass and light»
// (DSN-053): a capsule of glass, the rim of the focus, the ring of the main
// action, a matte surface. The screens take them from here only, so DSN-062
// changes how they look in one place: today the rim is a white line and the
// ring the one of the other screens.
//
// No part asks for TvRoot or a service of the app: the player draws them in
// an engine of its own, where there is neither (4.2). What they need comes
// as parameters.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlass, PaGlassLevel, PaGlassMode, PaMoonRing, PaMotion;

import '../../theme/kinolune_theme.dart' show KMotion;

/// A size of the specification, which counts in the pixels of a 1920×1080
/// frame, on the canvas of 960×540 points.
double tvPx(double pixels) => pixels / 2;

/// The colours of the TV mode. It is always dark and has none of its own:
/// colour comes from the film. The pairs of text and ground are checked in
/// `design/tokens/contrast.pairs.json`.
abstract final class TvColours {
  /// The bare room.
  static const room = Color(0xFF08080A);

  /// A matte surface: a row, a tile, a sheet at rest.
  static const matte = Color(0xFF141416);

  /// A key of the keyboard.
  static const key = Color(0xFF1F1F21);

  static const text = Color(0xFFF4F4F5);
  static const textSecond = Color(0xFFC7C7CC);

  /// Only on the bare room and on [matte], never on a picture or on glass.
  static const textThird = Color(0xFF96969C);

  /// White is the focus and nothing else.
  static const focus = Color(0xFFF4F4F5);
  static const onFocus = Color(0xFF08080A);
  static const onFocusSecond = Color(0xFF3A3A40);

  /// The lightest a ground may get under a caption, all of the light, the
  /// picture and the noise counted.
  static const captionCeiling = Color(0xFF4A4A4C);

  /// The weakest shade under words on a picture, of [room].
  static const pictureShade = .78;

  /// The weakest veil of glass with words on it, of [room]: one of [matte]
  /// would leave the second text at 4.7:1 over a white picture, not at 5.4:1.
  static const glassVeil = .74;
}

/// Where a piece of glass is.
enum TvGlassPlace {
  /// The capsules of the top bar, over the picture.
  bar,

  /// The panel and the sheet of the player, a short message.
  panel,

  /// The quick menu, the menu of a card, a dialog: a passing layer.
  menu,
}

/// Smoked glass. In rest there are at most two of them on the screen and one
/// passing one; inside it everything is [TvMatte].
class TvGlass extends StatelessWidget {
  const TvGlass({
    super.key,
    required this.place,
    this.radius,
    this.padding = EdgeInsets.zero,
    this.solid = false,
    required this.child,
  });

  final TvGlassPlace place;

  /// Null: a capsule for the bar, the corner of a panel for the others.
  final double? radius;
  final EdgeInsetsGeometry padding;

  /// The film is drawn by the system outside of Flutter (HDR window, Media3):
  /// glass would show a hole there. Also below an open passing layer.
  final bool solid;
  final Widget child;

  @override
  Widget build(BuildContext context) => PaGlass(
    level: place == TvGlassPlace.menu
        ? PaGlassLevel.thick
        : PaGlassLevel.regular,
    mode: solid ? PaGlassMode.opaque : null,
    // A quiet line: the strong edge is the focus.
    edge: .6,
    borderRadius: BorderRadius.circular(
      radius ?? (place == TvGlassPlace.bar ? 999 : tvPx(32)),
    ),
    padding: padding,
    child: child,
  );
}

/// The focus of a picture: a dark gap, then a line of white light round
/// [child], outside of its box. Nothing else has it, and nothing has it
/// without the focus.
class TvRim extends StatelessWidget {
  const TvRim({
    super.key,
    required this.focused,
    required this.radius,
    required this.child,
  });

  final bool focused;

  /// Of [child].
  final double radius;
  final Widget child;

  /// Without the gap the line is lost on a white cover (1.1:1); the dark
  /// between them makes it 20:1.
  static final gap = tvPx(3);
  static final line = tvPx(3);

  @override
  Widget build(BuildContext context) {
    final out = gap + line;
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned(
          left: -out,
          top: -out,
          right: -out,
          bottom: -out,
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: focused ? 1 : 0,
              duration: PaMotion.of(context).duration(KMotion.focus),
              child: CustomPaint(painter: _RimPainter(radius)),
            ),
          ),
        ),
      ],
    );
  }
}

class _RimPainter extends CustomPainter {
  const _RimPainter(this.radius);

  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    void stroke(double inset, double width, Color colour) => canvas.drawRRect(
      RRect.fromRectAndRadius(
        box.deflate(inset),
        Radius.circular(radius + TvRim.gap + TvRim.line - inset),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = colour,
    );
    stroke(TvRim.line + TvRim.gap / 2, TvRim.gap, TvColours.room);
    stroke(TvRim.line / 2, TvRim.line, TvColours.focus);
  }

  @override
  bool shouldRepaint(_RimPainter old) => old.radius != radius;
}

/// The ring of light round the main action, at most one on the screen: the
/// button is not white without the focus, the ring tells it apart.
class TvRing extends StatelessWidget {
  const TvRing({
    super.key,
    this.progress,
    this.busy = false,
    this.focused = false,
    required this.child,
  });

  /// The watched part, 0…1; null: a plain ring.
  final double? progress;

  /// Something is on its way.
  final bool busy;
  final bool focused;
  final Widget child;

  @override
  Widget build(BuildContext context) => PaMoonRing(
    progress: progress,
    busy: busy,
    active: focused,
    scale: 1.25,
    child: child,
  );
}

/// A surface of the content: rows, tiles, what lies on glass. No blur and no
/// edge.
class TvMatte extends StatelessWidget {
  const TvMatte({
    super.key,
    this.radius = 12,
    this.padding = EdgeInsets.zero,
    this.focused = false,
    this.chosen = false,
    required this.child,
  });

  final double radius;
  final EdgeInsetsGeometry padding;

  /// The remote stands on it: white, its words [TvColours.onFocus].
  final bool focused;

  /// Chosen and not in focus: lighter; a tick beside the words belongs to it.
  final bool chosen;
  final Widget child;

  /// The ink of what stands on it.
  static Color ink({required bool focused}) =>
      focused ? TvColours.onFocus : TvColours.text;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: PaMotion.of(context).duration(KMotion.focus),
    padding: padding,
    decoration: BoxDecoration(
      color: focused
          ? TvColours.focus
          : chosen
          ? Color.alphaBlend(
              TvColours.text.withValues(alpha: .16),
              TvColours.matte,
            )
          : TvColours.matte,
      borderRadius: BorderRadius.circular(radius),
    ),
    child: child,
  );
}
