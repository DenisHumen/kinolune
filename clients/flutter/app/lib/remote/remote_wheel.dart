// SPDX-License-Identifier: MPL-2.0
//
// The wheel of the phone remote (DSN-054): a disc of glass under the thumb.
// Its four sides are the arrows, the lens in the middle is OK. The side that
// was pressed lights up, and the ring round the lens answers with its own
// light. A thumb can also slide over it: every [swipeStep] of the way is one
// arrow, as on a real trackpad, with one click in the hand for each, so that
// nobody has to look down.
//
// One recognizer decides what a touch is ([TouchAtOnce]): it takes the touch
// the moment it lands, so nothing waits for a gesture arena. An arrow goes
// at once and again while it is held; OK goes when the finger leaves, and
// only if it did not slide: a thumb may rest on it.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'remote_protocol.dart';

class RemoteWheel extends StatefulWidget {
  const RemoteWheel({
    super.key,
    required this.size,
    required this.onPress,
    this.onHeld,
  });

  final double size;
  final ValueChanged<RemoteButton> onPress;

  /// The side is still down from the press before; null: [onPress] again.
  final ValueChanged<RemoteButton>? onHeld;

  /// How far the thumb goes for one arrow.
  static const swipeStep = 38.0;

  /// A thumb that moved this far slides; until then it rests.
  static const slop = 14.0;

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
  bool _ok = false;

  /// The side held down goes on until the finger leaves or slides.
  final _held = HoldRepeat();

  /// Where the touch landed; null: none.
  Offset? _from;

  /// The way since the last arrow of a slide.
  Offset _way = Offset.zero;
  bool _slides = false;

  @override
  void dispose() {
    _held.stop();
    _light.dispose();
    super.dispose();
  }

  void _down(Offset at) {
    final off = at - Offset(widget.size / 2, widget.size / 2);
    _from = off.distance <= widget.size / 2 ? at : null;
    _way = Offset.zero;
    _slides = false;
    if (_from == null) return;
    if (off.distance <= widget.size * _lens * .54) {
      setState(() => _ok = true);
      return;
    }
    final side = off.dx.abs() > off.dy.abs()
        ? (off.dx > 0 ? RemoteButton.right : RemoteButton.left)
        : (off.dy > 0 ? RemoteButton.down : RemoteButton.up);
    unawaited(HapticFeedback.lightImpact());
    _press(side);
    _held.start(() => _press(side, held: true));
  }

  void _move(Offset at, Offset by) {
    final from = _from;
    if (from == null) return;
    if (!_slides) {
      if ((at - from).distance < RemoteWheel.slop) return;
      _slides = true;
      _held.stop();
      _way = at - from;
      if (_ok) setState(() => _ok = false);
    } else {
      _way += by;
    }
    const step = RemoteWheel.swipeStep;
    while (_way.dx.abs() >= step || _way.dy.abs() >= step) {
      // One click for every step: the thumb counts them.
      unawaited(HapticFeedback.selectionClick());
      if (_way.dx.abs() >= _way.dy.abs()) {
        _press(_way.dx > 0 ? RemoteButton.right : RemoteButton.left);
        _way = Offset(_way.dx - step * _way.dx.sign, 0);
      } else {
        _press(_way.dy > 0 ? RemoteButton.down : RemoteButton.up);
        _way = Offset(0, _way.dy - step * _way.dy.sign);
      }
    }
  }

  void _up({required bool cancelled}) {
    _held.stop();
    final ok = _ok && !cancelled;
    _from = null;
    if (_ok) setState(() => _ok = false);
    if (!ok) return;
    unawaited(HapticFeedback.lightImpact());
    widget.onPress(RemoteButton.ok);
  }

  void _press(RemoteButton button, {bool held = false}) {
    (held ? widget.onHeld ?? widget.onPress : widget.onPress)(button);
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

  /// The lens in the middle, a part of the wheel.
  static const _lens = .37;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final size = widget.size;
    final lens = size * _lens;
    Widget arrow(
      Alignment at,
      IconData icon,
      String label,
      Key key,
      RemoteButton button,
    ) => Align(
      alignment: at,
      child: _Mark(
        key: key,
        label: label,
        size: size * .31,
        onPress: () => _press(button),
        child: Icon(
          icon,
          size: math.min(34, size * .155),
          color: KColors.textPrimary,
        ),
      ),
    );
    return TouchAtOnce(
      onDown: _down,
      onMove: _move,
      onUp: () => _up(cancelled: false),
      onCancel: () => _up(cancelled: true),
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
                          child: _Mark(
                            key: const ValueKey('remote-ok'),
                            label: l.remoteOk,
                            size: lens,
                            onPress: () => widget.onPress(RemoteButton.ok),
                            child: Text(
                              l.remoteOk,
                              textScaler: TextScaler.noScaling,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    fontSize: math.max(16, lens * .22),
                                    color: KColors.onArt,
                                    letterSpacing: .4,
                                  ),
                            ),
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

/// A place of the wheel: what is drawn there, and a button of its own for a
/// screen reader. The touches are the wheel's.
class _Mark extends StatelessWidget {
  const _Mark({
    super.key,
    required this.label,
    required this.size,
    required this.onPress,
    required this.child,
  });

  final String label;
  final double size;
  final VoidCallback onPress;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    onTap: onPress,
    excludeSemantics: true,
    child: SizedBox.square(
      dimension: size,
      child: Center(child: child),
    ),
  );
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

/// Something held down that goes on: once more after a moment, then quickly.
class HoldRepeat {
  Timer? _timer;

  void start(VoidCallback again) {
    stop();
    _timer = Timer(const Duration(milliseconds: 450), () {
      again();
      _timer = Timer.periodic(
        const Duration(milliseconds: 160),
        (_) => again(),
      );
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// A touch from the moment it lands: it is taken at once, a page that
/// scrolls under it does not get it. One finger at a time.
class TouchAtOnce extends StatelessWidget {
  const TouchAtOnce({
    super.key,
    required this.onDown,
    this.onMove,
    required this.onUp,
    required this.onCancel,
    required this.child,
  });

  final ValueChanged<Offset> onDown;
  final void Function(Offset at, Offset by)? onMove;
  final VoidCallback onUp;
  final VoidCallback onCancel;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    gestures: {
      _AtOnce: GestureRecognizerFactoryWithHandlers<_AtOnce>(
        _AtOnce.new,
        (r) => r.touch = this,
      ),
    },
    child: child,
  );
}

class _AtOnce extends OneSequenceGestureRecognizer {
  late TouchAtOnce touch;
  int? _pointer;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null) return;
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    resolve(GestureDisposition.accepted);
    invokeCallback('onDown', () => touch.onDown(event.localPosition));
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      invokeCallback(
        'onMove',
        () => touch.onMove?.call(event.localPosition, event.localDelta),
      );
    } else if (event is PointerUpEvent) {
      _pointer = null;
      invokeCallback('onUp', touch.onUp);
    } else if (event is PointerCancelEvent) {
      _pointer = null;
      invokeCallback('onCancel', touch.onCancel);
    }
    stopTrackingIfPointerNoLongerDown(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'touch at once';
}

/// A key of the remote: works on touch down, as a real one, and goes on
/// while it is held.
class RemoteKey extends StatefulWidget {
  const RemoteKey({
    super.key,
    required this.icon,
    required this.label,
    required this.onPress,
    this.size = 56,
    this.repeats = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPress;
  final double size;
  final bool repeats;

  @override
  State<RemoteKey> createState() => _RemoteKeyState();
}

class _RemoteKeyState extends State<RemoteKey> {
  final _held = HoldRepeat();
  bool _down = false;

  void _press(Offset _) {
    unawaited(HapticFeedback.lightImpact());
    widget.onPress();
    setState(() => _down = true);
    if (widget.repeats) _held.start(() => widget.onPress());
  }

  void _release() {
    _held.stop();
    if (mounted && _down) setState(() => _down = false);
  }

  @override
  void dispose() {
    _held.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    onTap: widget.onPress,
    excludeSemantics: true,
    child: TouchAtOnce(
      onDown: _press,
      onUp: _release,
      onCancel: _release,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: widget.size,
        height: widget.size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: KColors.overlay(_down ? .2 : 0),
        ),
        child: Icon(
          widget.icon,
          size: math.min(34, widget.size * .5),
          color: KColors.textPrimary,
        ),
      ),
    ),
  );
}
