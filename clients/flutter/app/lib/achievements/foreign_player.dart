// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: somebody else's player (the Twitch embed, a trailer in its
// site's player) is on the screen. Their terms allow nothing over it, so
// the achievement window waits. With `watching` (a stream or a VOD, not a
// trailer) silent updates wait as well (PKG-024, BUG-235).

import 'package:flutter/widgets.dart';

import '../integration/player.dart' show PlaybackActivity;

abstract final class ForeignPlayer {
  static final ValueNotifier<bool> open = ValueNotifier(false);
  static int _count = 0;

  static void _change(int by) {
    _count += by;
    // Called while the tree builds or goes away: listeners wait a moment.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => open.value = _count > 0,
    );
    WidgetsBinding.instance.scheduleFrame();
  }
}

/// Wraps the widget of such a player.
class ForeignPlayerScope extends StatefulWidget {
  const ForeignPlayerScope({
    super.key,
    required this.child,
    this.active = true,
    this.watching = false,
  });

  /// It is seen now (a trailer's frame waits invisible on the page).
  final bool active;

  /// The user watches it: an update must not restart the app.
  final bool watching;

  final Widget child;

  @override
  State<ForeignPlayerScope> createState() => _ForeignPlayerScopeState();
}

class _ForeignPlayerScopeState extends State<ForeignPlayerScope> {
  @override
  void initState() {
    super.initState();
    if (widget.active) ForeignPlayer._change(1);
    if (widget.watching) {
      // Listeners rebuild: not while the tree builds.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => PlaybackActivity.report(this, playing: true, holding: true),
      );
    }
  }

  @override
  void didUpdateWidget(ForeignPlayerScope old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) {
      ForeignPlayer._change(widget.active ? 1 : -1);
    }
  }

  @override
  void dispose() {
    if (widget.active) ForeignPlayer._change(-1);
    if (widget.watching) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => PlaybackActivity.forget(this),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
