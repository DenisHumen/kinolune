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
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;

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
    HardwareKeyboard.instance.addHandler(_onKey);
    PlayerScreen.anyOpen.addListener(_onPlayer);
  }

  @override
  void didUpdateWidget(TvIdleWatcher old) {
    super.didUpdateWidget(old);
    if (!widget.enabled) _wake(arm: false);
  }

  bool _onKey(KeyEvent event) {
    _wake();
    return false; // Never consumes the key.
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
    HardwareKeyboard.instance.removeHandler(_onKey);
    PlayerScreen.anyOpen.removeListener(_onPlayer);
    TvIdle._idle.value = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: widget.enabled ? (_) => _wake() : null,
    onPointerHover: widget.enabled ? (_) => _wake() : null,
    child: widget.child,
  );
}
