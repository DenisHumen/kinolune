// SPDX-License-Identifier: MPL-2.0
//
// Walks a screen of the TV mode as a person with a remote would: every arrow
// from every control.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_app.dart';

const tvWalkSize = Size(960, 540);
final _screen = Offset.zero & tvWalkSize;

const _arrows = [
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
];

/// The route [node] is in.
ModalRoute<Object?>? routeOfNode(FocusNode node) {
  final ctx = node.context;
  if (ctx == null || !ctx.mounted) return null;
  return ModalRoute.of(ctx);
}

/// What the user can focus on the top route: focusable, in the traversal
/// and at least partly on the screen.
List<FocusNode> _controls(ModalRoute<Object?> route) => [
  for (final n in FocusManager.instance.rootScope.traversalDescendants)
    if (n.context != null &&
        n is! FocusScopeNode &&
        n.canRequestFocus &&
        !n.skipTraversal &&
        n.context!.mounted &&
        routeOfNode(n) == route &&
        n.rect.width > 0 &&
        n.rect.height > 0 &&
        _screen.overlaps(n.rect))
      n,
];

String _name(FocusNode n) {
  final ctx = n.context;
  String? text;
  if (ctx != null && ctx.mounted) {
    void visit(Element e) {
      if (text != null) return;
      final w = e.widget;
      if (w is Text && (w.data?.isNotEmpty ?? false)) {
        text = w.data;
        return;
      }
      if (w is EditableText) {
        text = 'field «${w.controller.text}»';
        return;
      }
      e.visitChildren(visit);
    }

    (ctx as Element).visitChildren(visit);
  }
  final kind = ctx == null || !ctx.mounted
      ? n.runtimeType
      : (ctx as Element).widget.runtimeType;
  return '${text ?? n.debugLabel ?? ''} [$kind] @${n.rect}';
}

bool _isField(FocusNode n) {
  final ctx = n.context;
  return ctx != null &&
      ctx.mounted &&
      (ctx.widget is EditableText ||
          ctx.findAncestorWidgetOfExactType<EditableText>() != null);
}

/// Walks the screen on top from its current focus: every arrow from every
/// control reached. Fails on a lost focus, a control off screen, a text
/// field that keeps Up and Down, or a control in view never reached.
Future<void> expectNoTraps(
  WidgetTester t,
  String screen, {
  String? menu,
  bool upOpensTrailer = false,
  // A long page: this many controls, and nothing is said of the rest.
  int? most,
}) async {
  await settle(t, 4);
  var start = FocusManager.instance.primaryFocus;
  final route = start == null ? null : routeOfNode(start);
  // A screen that leaves focus outside itself: Down brings it in.
  if (start == null || route == null || !route.isCurrent) {
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    start = FocusManager.instance.primaryFocus;
  }
  expect(start, isNotNull, reason: '$screen: nothing focused');
  final top = routeOfNode(start!);
  expect(top?.isCurrent, isTrue, reason: '$screen: focus not on the screen');
  final seen = <FocusNode>{start};
  // A row that is built as it scrolls has new nodes each time it comes back:
  // the same card under the same key was reached already.
  String card(FocusNode n) {
    final keys = <String>[];
    n.context?.visitAncestorElements((e) {
      if (e.widget.key case final ValueKey<Object?> k) keys.add('${k.value}');
      return keys.length < 3;
    });
    return '${_name(n).split(' [').first} $keys';
  }

  final cards = <String>{card(start)};
  final all = <FocusNode>{..._controls(top!)};
  final queue = [start];
  // How each was come to: a card of a row that is built as it scrolls goes
  // while the walk is elsewhere, and is come to again by the same press.
  final way = <FocusNode, (FocusNode, LogicalKeyboardKey)>{};
  final problems = <String>[];
  while (queue.isNotEmpty && (most == null || seen.length < most)) {
    var from = queue.removeAt(0);
    if (!(from.context?.mounted ?? false)) {
      final came = way[from];
      if (came == null || !(came.$1.context?.mounted ?? false)) continue;
      came.$1.requestFocus();
      await settle(t, 3);
      await pressKey(t, came.$2);
      final again = FocusManager.instance.primaryFocus;
      if (again == null || !top.isCurrent || routeOfNode(again) != top) {
        continue;
      }
      seen.add(again);
      cards.add(card(again));
      from = again;
    }
    for (final key in _arrows) {
      if (!(from.context?.mounted ?? false)) break;
      from.requestFocus();
      await settle(t, 1);
      // As the D-pad got there: the element scrolled into view.
      if (from.context?.mounted ?? false) {
        await Scrollable.ensureVisible(from.context!);
      }
      await settle(t, 2);
      if (!top.isCurrent) break;
      await pressKey(t, key);
      if (!top.isCurrent &&
          upOpensTrailer &&
          key == LogicalKeyboardKey.arrowUp) {
        // UI-036: ↑ from the top row opens the trailer, Back closes it.
        await pressKey(t, LogicalKeyboardKey.escape);
        await settle(t, 8);
        if (top.isCurrent) continue;
      }
      if (!top.isCurrent) {
        // An arrow that closed the screen: a trap of another kind.
        problems.add('${key.debugName} from ${_name(from)} left the screen');
        fail('$screen: ${problems.join('\n')}');
      }
      final to = FocusManager.instance.primaryFocus;
      if (to == null || !(to.context?.mounted ?? false)) {
        problems.add('${key.debugName} from ${_name(from)}: focus lost');
        continue;
      }
      // Up from the top of a page goes to its section in the menu.
      if (to.debugLabel?.startsWith('menu-') ?? false) {
        if (to.debugLabel != menu) {
          problems.add(
            '${key.debugName} from ${_name(from)}: to ${to.debugLabel}',
          );
          fail('$screen:\n${problems.join('\n')}');
        }
        continue;
      }
      if (routeOfNode(to) != top) {
        problems.add(
          '${key.debugName} from ${_name(from)}: focus left the screen to '
          '${_name(to)}',
        );
        continue;
      }
      if (!_screen.inflate(1).overlaps(to.rect)) {
        problems.add(
          '${key.debugName} from ${_name(from)}: ${_name(to)} off screen',
        );
      }
      final up = key == LogicalKeyboardKey.arrowUp;
      if (_isField(from) &&
          (up || key == LogicalKeyboardKey.arrowDown) &&
          identical(to, from)) {
        // Kept in the field: fine only at the edge of the screen.
        final others = _controls(top).where(
          (n) => up
              ? n.rect.bottom <= from.rect.top
              : n.rect.top >= from.rect.bottom,
        );
        if (others.isNotEmpty) {
          problems.add('${key.debugName} kept in ${_name(from)}');
        }
      }
      all.addAll(_controls(top));
      cards.add(card(to));
      if (seen.add(to)) {
        queue.add(to);
        way[to] = (from, key);
      }
    }
  }
  final missed = most != null && queue.isNotEmpty
      ? const <FocusNode>[]
      : all.where(
          (n) =>
              !seen.contains(n) &&
              (n.context?.mounted ?? false) &&
              !cards.contains(card(n)),
        );
  for (final n in missed) {
    problems.add('never reached: ${_name(n)}');
  }
  expect(problems, isEmpty, reason: '$screen:\n${problems.join('\n')}');
}

/// Presses Back (Esc or gamepad B) until [route] is gone; false when it
/// stays (a trap).
Future<bool> backLeaves(
  WidgetTester t,
  ModalRoute<Object?> route, {
  required bool gamepad,
}) async {
  for (var i = 0; i < 6 && route.isActive; i++) {
    await pressKey(
      t,
      gamepad ? LogicalKeyboardKey.gameButtonB : LogicalKeyboardKey.escape,
    );
  }
  return !route.isActive;
}

ModalRoute<Object?> topRoute() =>
    routeOfNode(FocusManager.instance.primaryFocus!)!;
