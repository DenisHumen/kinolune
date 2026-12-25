// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Whether the focus is drawn in the player (DSN-054, the rule of the app's
/// own pages): on a TV always; elsewhere from the first key that moves it
/// until the next click or touch. A list opened with a finger has no white
/// row on it: the chosen one is told by its tick.
class PlayerFocusLook extends StatefulWidget {
  const PlayerFocusLook({super.key, this.always = false, required this.child});

  /// A TV: there is only the remote.
  final bool always;
  final Widget child;

  /// True where nothing says otherwise.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Look>()?.shown ?? true;

  @override
  State<PlayerFocusLook> createState() => _PlayerFocusLookState();
}

class _PlayerFocusLookState extends State<PlayerFocusLook> {
  static final _moving = <LogicalKeyboardKey>{
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.gameButtonA,
  };

  bool _keys = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (e is KeyDownEvent && _moving.contains(e.logicalKey)) _set(true);
    return false;
  }

  void _set(bool v) {
    if (v != _keys && mounted) setState(() => _keys = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _set(false),
    // The controls the mouse brought up show no frame (DSN-053).
    onPointerHover: (_) => _set(false),
    child: _Look(shown: widget.always || _keys, child: widget.child),
  );
}

class _Look extends InheritedWidget {
  const _Look({required this.shown, required super.child});

  final bool shown;

  @override
  bool updateShouldNotify(_Look old) => old.shown != shown;
}
