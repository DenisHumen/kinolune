// SPDX-License-Identifier: MPL-2.0
//
// A device as a thing (DSN-054): a phone, a tablet, a computer, a TV, a
// Kinolune server, drawn in the dark glass of the app. What answers is lit:
// the screen of a device that is on line gives light, one that is away is
// dark. What plays there stands on its screen.
//
// - [DeviceArt]: one device.
// - [DevicePath]: two of them with a line of light between: it runs while
//   something is on its way, stands when they are linked, is broken when
//   there is no way.
//
// The edges are the app's own ([PaSpectralEdge]): a plain line on a weak
// device, with «Reduce transparency» and high contrast.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../sync/device_sync.dart' show SyncDeviceKind;
import '../theme/kinolune_theme.dart';
import 'artwork.dart';

/// The device of [kind] in the drawings and beside its name where there is
/// no room for one.
IconData deviceIcon(SyncDeviceKind kind) => switch (kind) {
  SyncDeviceKind.phone => Icons.smartphone_rounded,
  SyncDeviceKind.tablet => Icons.tablet_mac_rounded,
  SyncDeviceKind.tv => Icons.tv_rounded,
  SyncDeviceKind.desktop => Icons.computer_rounded,
  SyncDeviceKind.server => Icons.dns_rounded,
};

/// The device the app runs on.
SyncDeviceKind thisDeviceKind(BuildContext context) {
  final d = KDensity.of(context);
  return d.isTv
      ? SyncDeviceKind.tv
      : d.isDesktop
      ? SyncDeviceKind.desktop
      : d.isCompact(context)
      ? SyncDeviceKind.phone
      : SyncDeviceKind.tablet;
}

class DeviceArt extends StatelessWidget {
  const DeviceArt({
    super.key,
    required this.kind,
    this.height = 96,
    this.lit = true,
    this.busy = false,
    this.artUrl,
    this.artSeed,
    this.icon,
    this.focus = false,
  });

  /// The remote or the keyboard is on it: the line of light of the focus
  /// goes round the thing itself.
  final bool focus;

  final SyncDeviceKind kind;

  /// Of the tallest one (a phone, a TV with its foot); the others are as
  /// tall beside it as they are in life.
  final double height;

  /// It answers.
  final bool lit;

  /// Something is on its way to it: the ring runs on its screen.
  final bool busy;

  /// The picture of what plays on it.
  final String? artUrl;

  /// The title, for a picture without a file; null: nothing plays.
  final String? artSeed;

  /// A sign on the screen (a tick when it is done).
  final IconData? icon;

  /// Width to [height].
  static double aspectOf(SyncDeviceKind kind) => switch (kind) {
    SyncDeviceKind.phone => .47,
    SyncDeviceKind.tablet => .98,
    SyncDeviceKind.desktop => 1.36,
    SyncDeviceKind.tv => 1.5,
    SyncDeviceKind.server => .94,
  };

  @override
  Widget build(BuildContext context) {
    final h = height, w = h * aspectOf(kind);
    return ExcludeSemantics(
      child: SizedBox(
        width: w,
        height: h,
        child: switch (kind) {
          SyncDeviceKind.phone => _screen(context, w, h, h * .105),
          SyncDeviceKind.tablet => Align(
            alignment: Alignment.bottomCenter,
            child: _screen(context, w, h * .74, h * .075),
          ),
          SyncDeviceKind.tv => Column(
            children: [
              _screen(context, w, h * .86, h * .055),
              // Two thin feet.
              SizedBox(
                width: w * .62,
                height: h * .1,
                child: CustomPaint(painter: _Feet(_line)),
              ),
            ],
          ),
          SyncDeviceKind.desktop => Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              _screen(context, w * .84, h * .7, h * .055),
              _Base(width: w, height: h * .065, line: _line),
            ],
          ),
          SyncDeviceKind.server => Align(
            alignment: Alignment.bottomCenter,
            child: _box(context, w, h * .66),
          ),
        },
      ),
    );
  }

  Color get _line => KColors.onArt.withValues(alpha: lit ? .5 : .24);

  /// What the body is made of: the lens of the main button.
  Color get _body => Color.alphaBlend(KColors.overlay(.03), KColors.lens);

  Widget _screen(BuildContext context, double w, double h, double r) {
    final bezel = math.max(
      2.0,
      h * (kind == SyncDeviceKind.tablet ? .04 : .026),
    );
    final seed = artSeed;
    final motion = PaMotion.of(context);
    return _Glowing(
      on: lit,
      focus: focus,
      radius: r,
      width: w,
      height: h,
      child: PaSpectralEdge(
        radius: r,
        light: lit ? PaEdgeLight.lit : PaEdgeLight.faint,
        scale: (h / 110).clamp(.7, 1.2),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _body,
            borderRadius: BorderRadius.circular(r),
          ),
          child: Padding(
            padding: EdgeInsets.all(bezel),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(math.max(1, r - bezel)),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedOpacity(
                    duration: motion.duration(KMotion.crossfadeArt),
                    opacity: lit ? 1 : 0,
                    child: const _ScreenLight(),
                  ),
                  if (seed != null)
                    AnimatedOpacity(
                      duration: motion.duration(KMotion.crossfadeArt),
                      opacity: lit ? 1 : .35,
                      child: Artwork(
                        url: artUrl,
                        seed: seed,
                        style: kind == SyncDeviceKind.phone
                            ? ArtStyle.poster
                            : ArtStyle.backdrop,
                      ),
                    ),
                  if (busy || icon != null) _sign(math.min(w, h) * .46),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sign(double side) => Center(
    child: SizedBox.square(
      dimension: side,
      child: busy
          ? PaMoonRing(busy: true, inset: side * .06, scale: side / 44)
          : Icon(icon, size: side, color: KColors.onArt),
    ),
  );

  /// A server: a small box with one light and a line of air under its lid.
  Widget _box(BuildContext context, double w, double h) {
    final r = h * .24;
    return _Glowing(
      on: lit,
      focus: focus,
      radius: r,
      width: w,
      height: h,
      child: PaSpectralEdge(
        radius: r,
        light: lit ? PaEdgeLight.lit : PaEdgeLight.faint,
        scale: (h / 80).clamp(.7, 1.2),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _body,
            borderRadius: BorderRadius.circular(r),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(r),
                child: AnimatedOpacity(
                  duration: PaMotion.of(context).duration(KMotion.crossfadeArt),
                  opacity: lit ? .7 : 0,
                  child: const _ScreenLight(),
                ),
              ),
              Positioned(
                left: w * .16,
                right: w * .16,
                top: h * .3,
                height: math.max(1, h * .022),
                child: ColoredBox(color: KColors.onArt.withValues(alpha: .16)),
              ),
              if (busy || icon != null)
                Padding(
                  padding: EdgeInsets.only(top: h * .22),
                  child: _sign(h * .44),
                )
              else
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: h * .22,
                  child: Center(
                    child: _Lamp(size: math.max(3, h * .075), on: lit),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The light the device gives to what is round it.
class _Glowing extends StatelessWidget {
  const _Glowing({
    required this.on,
    required this.focus,
    required this.radius,
    required this.width,
    required this.height,
    required this.child,
  });

  final bool on;
  final bool focus;
  final double radius;
  final double width;
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: PaMotion.of(context).duration(KMotion.crossfadeArt),
    width: width,
    height: height,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      boxShadow: [
        BoxShadow(
          color: KColors.onArt.withValues(
            alpha: focus
                ? .2
                : on
                ? .1
                : 0,
          ),
          blurRadius: height * (focus ? .6 : .42),
        ),
      ],
    ),
    child: PaSpectralEdge(
      radius: radius,
      light: PaEdgeLight.focus,
      gap: 5,
      scale: KDensity.of(context).isTv ? 1.25 : 1,
      visible: focus,
      child: child,
    ),
  );
}

/// A screen that is on, seen in the dark: light from its upper corner.
class _ScreenLight extends StatelessWidget {
  const _ScreenLight();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: RadialGradient(
        center: const Alignment(-.5, -1),
        radius: 1.5,
        colors: [
          for (final a in const [.34, .24, .15, .08, .04])
            KColors.onArt.withValues(alpha: a),
        ],
        stops: const [0, .25, .5, .75, 1],
      ),
    ),
  );
}

class _Lamp extends StatelessWidget {
  const _Lamp({required this.size, required this.on});

  final double size;
  final bool on;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: KColors.onArt.withValues(alpha: on ? .95 : .22),
      boxShadow: [
        if (on)
          BoxShadow(
            color: KColors.onArt.withValues(alpha: .5),
            blurRadius: size * 2,
          ),
      ],
    ),
  );
}

class _Feet extends CustomPainter {
  const _Feet(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = math.max(1, size.height * .16)
      ..strokeCap = StrokeCap.round;
    for (final s in const [-1.0, 1.0]) {
      final x = size.width / 2 + s * size.width * .42;
      canvas.drawLine(
        Offset(x, size.height * .1),
        Offset(x + s * size.width * .06, size.height * .9),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_Feet old) => old.color != color;
}

/// The keyboard half of a computer, seen from its edge.
class _Base extends StatelessWidget {
  const _Base({required this.width, required this.height, required this.line});

  final double width;
  final double height;
  final Color line;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          line,
          line.withValues(alpha: line.a * .3),
        ],
      ),
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(height * .2),
        bottom: Radius.circular(height),
      ),
    ),
  );
}

/// How the way between two devices is.
enum PathState {
  /// Not asked for yet: a few dots.
  idle,

  /// Light runs along it.
  busy,

  /// A whole line of light.
  open,

  /// Broken in the middle.
  broken,
}

/// Two devices and the way between them, as wide as it is given (up to
/// [maxWidth]).
class DevicePath extends StatelessWidget {
  const DevicePath({
    super.key,
    required this.from,
    required this.to,
    required this.state,
    this.semanticLabel,
    this.maxWidth = 420,
  });

  final Widget from;
  final Widget to;
  final PathState state;
  final String? semanticLabel;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticLabel,
    image: semanticLabel != null,
    child: Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Row(
          children: [
            from,
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: PathLine(state: state),
              ),
            ),
            to,
          ],
        ),
      ),
    ),
  );
}

/// The line alone.
class PathLine extends StatefulWidget {
  const PathLine({super.key, required this.state});

  final PathState state;

  @override
  State<PathLine> createState() => _PathLineState();
}

class _PathLineState extends State<PathLine>
    with SingleTickerProviderStateMixin {
  late final _run = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  void _follow() {
    if (widget.state == PathState.busy && !PaMotion.of(context).reduceMotion) {
      if (!_run.isAnimating) _run.repeat();
    } else {
      _run.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(PathLine old) {
    super.didUpdateWidget(old);
    _follow();
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: widget.state == PathState.open ? 1 : 0),
    duration: PaMotion.of(context).duration(const Duration(milliseconds: 520)),
    curve: Curves.easeOutCubic,
    // The wave runs alone: the devices beside it are not painted again.
    builder: (context, open, _) => RepaintBoundary(
      child: CustomPaint(
        size: const Size(double.infinity, 28),
        painter: _PathPainter(
          run: _run,
          state: widget.state,
          open: open,
          still: PaMotion.of(context).reduceMotion,
          light: KColors.onArt,
          problem: KColors.statusProblem,
        ),
      ),
    ),
  );
}

class _PathPainter extends CustomPainter {
  _PathPainter({
    required this.run,
    required this.state,
    required this.open,
    required this.still,
    required this.light,
    required this.problem,
  }) : super(repaint: run);

  final Animation<double> run;
  final PathState state;

  /// 0..1: how much of the whole line is there.
  final double open;
  final bool still;
  final Color light;
  final Color problem;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 8) return;
    final y = size.height / 2;
    final dots = math.max(3, (size.width / 13).floor());
    final step = size.width / dots;
    final mid = size.width / 2;
    for (var i = 0; i < dots; i++) {
      final x = (i + .5) * step;
      if (state == PathState.broken && (x - mid).abs() < step * 1.3) continue;
      var a = .26 * (1 - open);
      if (state == PathState.busy) {
        // A short wave of light from the first to the second.
        final at = still ? .5 : run.value * 1.4 - .2;
        final near = 1 - ((x / size.width - at).abs() / .2).clamp(0.0, 1.0);
        a = still ? .5 : .2 + .8 * near * near;
      }
      if (a <= .01) continue;
      canvas.drawCircle(
        Offset(x, y),
        1.5,
        Paint()..color = light.withValues(alpha: a),
      );
    }
    if (state == PathState.broken) {
      final p = Paint()
        ..color = problem
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      canvas
        ..drawLine(Offset(mid - 4.5, y - 4.5), Offset(mid + 4.5, y + 4.5), p)
        ..drawLine(Offset(mid + 4.5, y - 4.5), Offset(mid - 4.5, y + 4.5), p);
    }
    if (open > 0) {
      // From both ends to the middle.
      final reach = mid * open;
      final glow = Paint()
        ..color = light.withValues(alpha: .28 * open)
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
      final line = Paint()
        ..color = light.withValues(alpha: .92)
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      for (final (a, b) in [
        (Offset(0, y), Offset(reach, y)),
        (Offset(size.width, y), Offset(size.width - reach, y)),
      ]) {
        canvas
          ..drawLine(a, b, glow)
          ..drawLine(a, b, line);
      }
    }
  }

  @override
  bool shouldRepaint(_PathPainter old) =>
      old.state != state || old.open != open || old.still != still;
}

/// A code to compare on two screens or to type on the other one: large, in
/// groups, on a quiet plate.
class CodePlate extends StatelessWidget {
  const CodePlate(this.code, {super.key, this.textKey});

  final String code;
  final Key? textKey;

  @override
  Widget build(BuildContext context) => Center(
    heightFactor: 1,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: KColors.overlay(.08),
        borderRadius: BorderRadius.circular(KDensity.of(context).controlRadius),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          code,
          key: textKey,
          maxLines: 1,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            letterSpacing: 3,
          ),
        ),
      ),
    ),
  );
}
