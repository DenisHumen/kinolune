// SPDX-License-Identifier: MPL-2.0
//
// The wheel of the phone remote (DSN-054): a disc of glass under the thumb.
// Its four sides are the arrows, the lens in the middle is OK. The side that
// was pressed lights up, and the ring round the lens answers with its own
// light. A thumb can also slide over it: every [swipeStep] of the way is one
// arrow, as on a real trackpad, so that nobody has to look down.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'remote_protocol.dart';

class RemoteWheel extends StatefulWidget {
  const RemoteWheel({super.key, required this.size, required this.onPress});

  final double size;
  final ValueChanged<RemoteButton> onPress;

  /// How far the thumb goes for one arrow.
  static const swipeStep = 38.0;

  @override
  State<RemoteWheel> createState() => _RemoteWheelState();
}

class _RemoteWheelState extends State<RemoteWheel>
    with SingleTickerProviderStateMixin {
  /// The light of the side pressed last, going out.
  late final _light = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  Offset _side = Offset.zero;
  Offset _way = Offset.zero;
  bool _ok = false;

  @override
  void dispose() {
    _light.dispose();
    super.dispose();
  }

  void _press(RemoteButton button) {
    widget.onPress(button);
    final side = switch (button) {
      RemoteButton.up => const Offset(0, -1),
      RemoteButton.down => const Offset(0, 1),
      RemoteButton.left => const Offset(-1, 0),
      RemoteButton.right => const Offset(1, 0),
      _ => Offset.zero,
    };
    setState(() => _side = side);
    // Lit at once, out slowly.
    _light
      ..value = 1
      ..reverse();
  }

  void _slide(DragUpdateDetails d) {
    _way += d.delta;
    const step = RemoteWheel.swipeStep;
    while (_way.dx.abs() >= step || _way.dy.abs() >= step) {
      if (_way.dx.abs() >= _way.dy.abs()) {
        _press(_way.dx > 0 ? RemoteButton.right : RemoteButton.left);
        _way = Offset(_way.dx - step * _way.dx.sign, 0);
      } else {
        _press(_way.dy > 0 ? RemoteButton.down : RemoteButton.up);
        _way = Offset(0, _way.dy - step * _way.dy.sign);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final size = widget.size;
    final lens = size * .37;
    Widget arrow(
      Alignment at,
      IconData icon,
      String label,
      Key key,
      RemoteButton button,
    ) => Align(
      alignment: at,
      child: RemoteKey(
        key: key,
        icon: icon,
        label: label,
        size: size * .31,
        light: false,
        onPress: () => _press(button),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onPanStart: (_) => _way = Offset.zero,
      onPanUpdate: _slide,
      child: SizedBox.square(
        dimension: size,
        child: PaGlass(
          level: PaGlassLevel.regular,
          borderRadius: BorderRadius.circular(size / 2),
          child: AnimatedBuilder(
            animation: _light,
            builder: (context, child) => CustomPaint(
              painter: _SideLight(
                side: _side,
                strength: Curves.easeOut.transform(_light.value),
                colour: KColors.onArt,
              ),
              child: child,
            ),
            child: Stack(
              children: [
                arrow(
                  const Alignment(0, -.96),
                  Icons.keyboard_arrow_up_rounded,
                  l.remoteUp,
                  const ValueKey('remote-up'),
                  RemoteButton.up,
                ),
                arrow(
                  const Alignment(0, .96),
                  Icons.keyboard_arrow_down_rounded,
                  l.remoteDown,
                  const ValueKey('remote-down'),
                  RemoteButton.down,
                ),
                arrow(
                  const Alignment(-.96, 0),
                  Icons.keyboard_arrow_left_rounded,
                  l.remoteLeft,
                  const ValueKey('remote-left'),
                  RemoteButton.left,
                ),
                arrow(
                  const Alignment(.96, 0),
                  Icons.keyboard_arrow_right_rounded,
                  l.remoteRight,
                  const ValueKey('remote-right'),
                  RemoteButton.right,
                ),
                Center(
                  child: AnimatedScale(
                    scale: _ok ? .95 : 1,
                    duration: PaMotion.of(context).fast,
                    child: SizedBox.square(
                      dimension: lens,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: KColors.lens,
                          boxShadow: [
                            BoxShadow(
                              color: KColors.sunken.withValues(alpha: .5),
                              blurRadius: 16,
                            ),
                          ],
                        ),
                        child: PaMoonRing(
                          greet: true,
                          active: _ok,
                          inset: lens * .055,
                          scale: lens / 62,
                          child: RemoteKey(
                            key: const ValueKey('remote-ok'),
                            label: l.remoteOk,
                            size: lens,
                            light: false,
                            repeats: false,
                            onDown: (v) => setState(() => _ok = v),
                            onPress: () => widget.onPress(RemoteButton.ok),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The side of the wheel under the thumb: light from the rim, fading before
/// it reaches the lens.
class _SideLight extends CustomPainter {
  const _SideLight({
    required this.side,
    required this.strength,
    required this.colour,
  });

  final Offset side;
  final double strength;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    if (strength <= 0 || side == Offset.zero) return;
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    final at = c + side * r * .92;
    canvas
      ..save()
      ..clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r - .5)))
      ..drawCircle(
        at,
        r * .95,
        Paint()
          ..shader = RadialGradient(
            colors: [
              for (final a in const [.38, .26, .13, .04, .0])
                colour.withValues(alpha: a * strength),
            ],
            stops: const [0, .28, .55, .8, 1],
          ).createShader(Rect.fromCircle(center: at, radius: r * .95)),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_SideLight old) =>
      old.strength != strength || old.side != side || old.colour != colour;
}

/// A key of the remote: works on touch down, as a real one, and goes on
/// while it is held.
class RemoteKey extends StatefulWidget {
  const RemoteKey({
    super.key,
    this.icon,
    required this.label,
    required this.onPress,
    this.size = 56,
    this.light = true,
    this.repeats = true,
    this.onDown,
  });

  final IconData? icon;
  final String label;
  final VoidCallback onPress;
  final double size;

  /// Lights up under the finger by itself.
  final bool light;
  final bool repeats;
  final ValueChanged<bool>? onDown;

  @override
  State<RemoteKey> createState() => _RemoteKeyState();
}

class _RemoteKeyState extends State<RemoteKey> {
  Timer? _hold;
  bool _down = false;

  void _press() {
    unawaited(HapticFeedback.lightImpact());
    widget.onPress();
    setState(() => _down = true);
    widget.onDown?.call(true);
    if (!widget.repeats) return;
    _hold = Timer(const Duration(milliseconds: 450), () {
      _hold = Timer.periodic(
        const Duration(milliseconds: 160),
        (_) => widget.onPress(),
      );
    });
  }

  void _release() {
    _hold?.cancel();
    if (!mounted || !_down) return;
    setState(() => _down = false);
    widget.onDown?.call(false);
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    onTap: widget.onPress,
    excludeSemantics: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _press(),
      onTapUp: (_) => _release(),
      onTapCancel: _release,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: widget.size,
        height: widget.size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: KColors.overlay(widget.light && _down ? .2 : 0),
        ),
        child: widget.icon == null
            ? Text(
                widget.label,
                textScaler: TextScaler.noScaling,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontSize: math.max(16, widget.size * .22),
                  color: KColors.onArt,
                  letterSpacing: .4,
                ),
              )
            : Icon(
                widget.icon,
                size: math.min(34, widget.size * .5),
                color: KColors.textPrimary,
              ),
      ),
    ),
  );
}
