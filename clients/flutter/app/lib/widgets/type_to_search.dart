// SPDX-License-Identifier: MPL-2.0
//
// Typing on a page with a search field starts its search (UI-070, BUG-343):
// which keys count, and when the page is the one that takes them.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../shell/section_active.dart';
import '../theme/kinolune_theme.dart';

/// The letter [e] types into the search of the page of [context], null when
/// the key is not for it: a TV, a shortcut, a text field that has the
/// keyboard, a page that is not the one on screen.
String? typedForSearch(BuildContext context, KeyEvent e) {
  if (e is! KeyDownEvent || KDensity.of(context).isTv) return null;
  // BUG-170: the shell keeps every section alive, each with its own
  // navigator, so the page of a hidden section and a page under a dialog of
  // the root navigator are "current" too.
  if (!_onScreen(context)) return null;
  if (!TickerMode.valuesOf(context).enabled) return null;
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused != null &&
      (focused.widget is EditableText ||
          focused.findAncestorWidgetOfExactType<EditableText>() != null)) {
    return null;
  }
  final ch = e.character;
  // «/» opens the Search of the whole library (UI-045).
  if (ch == null || ch.trim().isEmpty || ch == '/') return null;
  if (ch.codeUnitAt(0) < 0x20 || ch.codeUnitAt(0) == 0x7f) return null;
  final keys = HardwareKeyboard.instance;
  if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
    return null;
  }
  return ch;
}

/// Whether the page is what the user sees: its shell section is the one on
/// screen and every route around it, up to the root navigator, is the top
/// one.
bool _onScreen(BuildContext context) {
  final section = context.getInheritedWidgetOfExactType<SectionActive>();
  if (section != null && !section.active) return false;
  BuildContext? at = context;
  while (at != null) {
    final route = ModalRoute.of(at);
    if (route == null) return true;
    if (!route.isCurrent) return false;
    at = route.navigator?.context;
  }
  return true;
}
