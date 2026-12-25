// SPDX-License-Identifier: MPL-2.0
//
// Text to read with a remote or a keyboard (DSN-054; before: the log of
// «Состояние», UI-017): it takes the focus, the arrows and Page Up / Down
// scroll the list it lies in, and at the ends of the text they go on to the
// next element.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class KeyScroll extends StatefulWidget {
  const KeyScroll({
    super.key,
    required this.controller,
    required this.child,
    this.autofocus = false,
    this.onFocusChange,
  });

  final ScrollController controller;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final Widget child;

  @override
  State<KeyScroll> createState() => _KeyScrollState();
}

class _KeyScrollState extends State<KeyScroll> {
  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || !widget.controller.hasClients) {
      return KeyEventResult.ignored;
    }
    final p = widget.controller.position;
    final step = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowUp => -72.0,
      LogicalKeyboardKey.arrowDown => 72.0,
      LogicalKeyboardKey.pageUp => -p.viewportDimension * .9,
      LogicalKeyboardKey.pageDown => p.viewportDimension * .9,
      _ => 0.0,
    };
    if (step == 0 ||
        (step < 0 && p.pixels <= p.minScrollExtent) ||
        (step > 0 && p.pixels >= p.maxScrollExtent)) {
      return KeyEventResult.ignored;
    }
    p.jumpTo((p.pixels + step).clamp(p.minScrollExtent, p.maxScrollExtent));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: widget.autofocus,
    debugLabel: 'key-scroll',
    onKeyEvent: _key,
    onFocusChange: widget.onFocusChange,
    child: widget.child,
  );
}
