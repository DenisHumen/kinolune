// SPDX-License-Identifier: MPL-2.0
//
// «Back» on the pages of a TV (DSN-064, docs/design/tv-mode.md 5.2, 5.3): a
// press is one step back, held for 0.6 s it opens the quick menu from
// anywhere. A press works on release, so a hold does not go back first.
//
// What is over the pages (a menu, a dialog, the player) never comes here:
// there «Back» works at once.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../widgets/key_hold.dart';
import '../quick_menu/quick_menu.dart';
import '../tv_root.dart';

class TvBack extends StatefulWidget {
  const TvBack({super.key, required this.back, required this.child});

  /// One step back.
  final VoidCallback back;
  final Widget child;

  static const hold = Duration(milliseconds: 600);

  @override
  State<TvBack> createState() => _TvBackState();
}

class _TvBackState extends State<TvBack> {
  static final _keys = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.gameButtonB,
  };

  LogicalKeyboardKey? _key;
  late final _hold = KeyHold(
    after: TvBack.hold,
    onPress: _press,
    onHold: () => toggleTvQuickMenu(TvRoot.maybeOf(context)),
  );

  void _press() {
    if (!mounted) return;
    // The key of the system: where there is nowhere to go back to, Android
    // takes the person out of the app, as if the key had not been taken.
    if (_key == LogicalKeyboardKey.goBack) {
      unawaited(_system(Navigator.of(context, rootNavigator: true)));
    } else {
      widget.back();
    }
  }

  static Future<void> _system(NavigatorState root) async {
    if (!await root.maybePop()) await SystemNavigator.pop();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (!_keys.contains(event.logicalKey)) return KeyEventResult.ignored;
    _key = event.logicalKey;
    _hold.handle(event);
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _hold.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    onFocusChange: (inside) {
      if (!inside) _hold.cancel();
    },
    child: widget.child,
  );
}
