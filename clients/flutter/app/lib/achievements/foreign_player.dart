// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: somebody else's player (the Twitch embed, a trailer in its
// site's player) is on the screen. Their terms allow nothing over it, so
// the achievement window waits.

import 'package:flutter/widgets.dart';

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
  });

  /// It is seen now (a trailer's frame waits invisible on the page).
  final bool active;

  final Widget child;

  @override
  State<ForeignPlayerScope> createState() => _ForeignPlayerScopeState();
}

class _ForeignPlayerScopeState extends State<ForeignPlayerScope> {
  @override
  void initState() {
    super.initState();
    if (widget.active) ForeignPlayer._change(1);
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
