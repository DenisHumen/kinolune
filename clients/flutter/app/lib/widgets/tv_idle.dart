// SPDX-License-Identifier: MPL-2.0
//
// Idle dim on a TV (TV-003, research 01 §4.4 «Idle dim»): after a few
// seconds without the remote, what is not in focus fades to 0.6 and the
// focused element grows 2 % more, so the eye finds it from the sofa. Any
// key or pointer brings everything back at once. Never while a player is
// open (it hides its own controls) and only after the first input since
// start, so a screen nobody has touched yet stays as it is.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import '../theme/kinolune_theme.dart';
import '../tv_mode/tv_input_signal.dart';

/// How long without input before the dim.
const tvIdleAfter = Duration(seconds: 8);

/// Opacity of what is not in focus while idle.
const tvIdleDimOpacity = 0.6;

/// Extra scale of the focused element while idle.
const tvIdleFocusBoost = 1.02;

/// Whether the TV is idle now; [TvIdleWatcher] drives it.
class TvIdle {
  TvIdle._();

  static final ValueNotifier<bool> _idle = ValueNotifier(false);

  /// True while the dim is on.
  static ValueListenable<bool> get idle => _idle;

  @visibleForTesting
  static void reset() => _idle.value = false;
}

/// Watches the input of a TV app ([enabled]) and turns [TvIdle.idle] on
/// after [after] without it.
class TvIdleWatcher extends StatefulWidget {
  const TvIdleWatcher({
    super.key,
    required this.enabled,
    required this.child,
    this.after = tvIdleAfter,
  });

  final bool enabled;
  final Duration after;
  final Widget child;

  @override
  State<TvIdleWatcher> createState() => _TvIdleWatcherState();
}

class _TvIdleWatcherState extends State<TvIdleWatcher> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.enabled) _listen();
    PlayerScreen.anyOpen.addListener(_onPlayer);
  }

  /// DSN-061: one signal for the remote, a gamepad, a phone and the mouse.
  void _listen() => TvInputSignal.instance
    ..attach()
    ..addListener(_wake);

  void _deafen() => TvInputSignal.instance
    ..removeListener(_wake)
    ..detach();

  @override
  void didUpdateWidget(TvIdleWatcher old) {
    super.didUpdateWidget(old);
    if (widget.enabled == old.enabled) return;
    if (widget.enabled) return _listen();
    _deafen();
    _wake(arm: false);
  }

  void _onPlayer() => _wake(arm: !PlayerScreen.anyOpen.value);

  /// Input: everything bright again, the countdown starts over.
  void _wake({bool arm = true}) {
    _timer?.cancel();
    _timer = null;
    if (TvIdle._idle.value) TvIdle._idle.value = false;
    if (!arm || !widget.enabled || PlayerScreen.anyOpen.value) return;
    _timer = Timer(widget.after, () {
      _timer = null;
      if (mounted && widget.enabled && !PlayerScreen.anyOpen.value) {
        TvIdle._idle.value = true;
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (widget.enabled) _deafen();
    PlayerScreen.anyOpen.removeListener(_onPlayer);
    TvIdle._idle.value = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The idle dim of one element (TV-003): fades [child] to [opacity] over
/// [duration]. Unlike [AnimatedOpacity] it adds no compositing layer while
/// fully opaque, so a card at rest paints exactly as without it (same
/// clipping, same pixels) on every device, and the element tree never
/// changes when the dim comes and goes.
class TvIdleDim extends StatelessWidget {
  const TvIdleDim({
    super.key,
    required this.opacity,
    required this.duration,
    required this.child,
  });

  /// Target opacity, 0..1.
  final double opacity;
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: opacity),
    duration: duration,
    builder: (_, value, child) => _LightOpacity(opacity: value, child: child),
    child: child,
  );
}

/// The caption under a card on a TV: it is outside the card's own focus, so
/// it fades here together with the card, and stays bright under the card in
/// focus. A direct child of the column that holds the card.
class TvIdleCaption extends StatelessWidget {
  const TvIdleCaption({super.key, required this.child});

  final Widget child;

  /// Whether the focus is on the card in the same column. No input moves the
  /// focus while idle, so it is enough to look when the dim comes.
  static bool _cardFocused(BuildContext context) {
    Element? column;
    context.visitAncestorElements((e) {
      if (e.widget is! Flex) return true;
      column = e;
      return false;
    });
    var found = false;
    final focus = FocusManager.instance.primaryFocus?.context;
    // The page of the focus may be leaving the tree in this very frame.
    var leaving = focus == null || !focus.mounted;
    assert(() {
      leaving = leaving || !(focus! as Element).debugIsActive;
      return true;
    }());
    if (leaving) return false;
    focus!.visitAncestorElements((e) {
      found = identical(e, column);
      return !found;
    });
    return found;
  }

  @override
  Widget build(BuildContext context) => KDensity.of(context).isTv
      ? ValueListenableBuilder<bool>(
          valueListenable: TvIdle.idle,
          child: child,
          builder: (context, idle, child) => TvIdleDim(
            opacity: idle && !_cardFocused(context) ? tvIdleDimOpacity : 1,
            duration: PaMotion.of(context)
                .duration(idle ? KMotion.focusOut * 3 : KMotion.focus),
            child: child!,
          ),
        )
      : child;
}

class _LightOpacity extends SingleChildRenderObjectWidget {
  const _LightOpacity({required this.opacity, super.child});

  final double opacity;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLightOpacity(opacity);

  @override
  void updateRenderObject(BuildContext context, _RenderLightOpacity r) =>
      r.opacity = opacity;
}

/// Paints the child straight through at full opacity; only a partly
/// transparent child gets an [OpacityLayer] (and needs compositing).
class _RenderLightOpacity extends RenderProxyBox {
  _RenderLightOpacity(double opacity) : _alpha = _toAlpha(opacity);

  static int _toAlpha(double o) => (o.clamp(0.0, 1.0) * 255).round();

  int _alpha;

  set opacity(double value) {
    final alpha = _toAlpha(value);
    if (alpha == _alpha) return;
    final wasOpaque = _alpha == 255;
    _alpha = alpha;
    if (wasOpaque != (alpha == 255)) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _alpha < 255;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || _alpha == 0) {
      layer = null;
      return;
    }
    if (_alpha == 255) {
      layer = null;
      context.paintChild(child, offset);
      return;
    }
    layer = context.pushOpacity(
      offset,
      _alpha,
      super.paint,
      oldLayer: layer as OpacityLayer?,
    );
  }
}
