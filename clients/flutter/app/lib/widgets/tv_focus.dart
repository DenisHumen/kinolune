// SPDX-License-Identifier: MPL-2.0
//
// The TV focus engine (TV-002, 01 §4.2): how the D-pad moves between the
// rows of a page on Android TV, on top of Flutter's Focus, Shortcuts and
// FocusTraversalGroup.
//
// - Up and Down go to the nearest row, never past it: a short row under a
//   long one is not skipped (the focus guide between rows of different
//   width), its element nearest to the focused one takes focus.
// - Each row remembers its last focused element and gets it back when
//   focus comes into the row from above or below (Leanback, tvOS).
// - Left and Right stay on the line: at its end focus stays instead of
//   jumping diagonally into another row, often off the screen.
// - A just focused element stays on screen while the page around it
//   settles (rows built again above the view by estimate, Home's banner).
// - Back in a row scrolled away from its start first scrolls it back
//   ([TvFocus.backToRowStart]); the shell then goes back a page or to the
//   menu.
//
// A row is a horizontal Scrollable (MediaRow, the episode and cast rows,
// chip bars), so screens need nothing of their own. Up and Down on pages
// without rows (settings, forms, grids) keep Flutter's own geometric
// traversal. Left and Right at the end of a line off a row go on to the
// nearest element that way on the page («Try the demo» left of «Get
// started»), never to the menu. The arrows leave a text field
// when the caret has nowhere to go; Flutter's move at the edge of a page
// never lands on a page under it; Back that no page took closes what is
// open, dialogs and the pages over the shell alike (BUG-257), and a held OK
// or Back works once. The initial focus on Play (detail screens) and the long OK /
// Select for the context menu are in the screens and [KFocusable].
//
// UI-065: a D-pad move that changed focus ticks softly and OK / Select on
// an element plays the select sound ([UiSounds] decides whether to play).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/rendering.dart'
    show ScrollDirection, SliverMultiBoxAdaptorParentData;
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../platform/key_press.dart' show keyPressFirst;
import '../tv_mode/keyboard/tv_system_keys.dart';
import 'focusable.dart' show clearOfBar, wholeOnTv;
import 'popup_route_watch.dart';

/// Turns the TV focus engine on for everything below (the app on TV).
class TvFocusEngine extends StatefulWidget {
  const TvFocusEngine({
    super.key,
    this.enabled = true,
    this.above,
    required this.child,
  });

  final bool enabled;

  /// An element above the navigator (the demo's banner, PKG-013). Moves stop
  /// at the edge of the navigator's page, so Up from the top edge goes here;
  /// not while a dialog or a menu is open. Skipped while it is not on screen.
  final FocusNode? above;
  final Widget child;

  @override
  State<TvFocusEngine> createState() => _TvFocusEngineState();
}

class _TvFocusEngineState extends State<TvFocusEngine> {
  late final _action = _TvDirectionalFocusAction(() => widget.above);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_remember);
    HardwareKeyboard.instance.addHandler(_keySound);
    FocusManager.instance.addEarlyKeyEventHandler(_early);
    keyPressFirst.add(_late);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_remember);
    HardwareKeyboard.instance.removeHandler(_keySound);
    FocusManager.instance.removeEarlyKeyEventHandler(_early);
    keyPressFirst.remove(_late);
    super.dispose();
  }

  static final _selectKeys = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  };

  static final _arrows = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };

  static final _backKeys = {
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.gameButtonB,
  };

  /// UI-065: Back plays the back sound (dialogs and pages alike) and OK /
  /// Select on an element (not in a text field) the select sound; the key
  /// itself goes on as before.
  bool _keySound(KeyEvent e) {
    if (_arrows.contains(e.logicalKey)) {
      _TvDirectionalFocusAction._held = switch (e) {
        KeyRepeatEvent() => _TvDirectionalFocusAction._held + 1,
        _ => 0,
      };
    }
    if (!widget.enabled || e is! KeyDownEvent) return false;
    if (_backKeys.contains(e.logicalKey)) {
      UiSounds.play(UiSound.back);
      return false;
    }
    if (!_selectKeys.contains(e.logicalKey)) return false;
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (node == null || node is FocusScopeNode || ctx == null) return false;
    if (ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null) {
      return false;
    }
    UiSounds.play(UiSound.select);
    return false;
  }

  /// Keys that went down on a covered page: their «up» is for nobody.
  final _dropped = <LogicalKeyboardKey>{};

  KeyEventResult _early(KeyEvent e) =>
      _late(e) ? KeyEventResult.handled : KeyEventResult.ignored;

  /// A window takes the focus a moment after it opened. The second press of a
  /// quick «OK, OK» was still for the button under it, and two windows stood
  /// one over the other (BUG-741).
  bool _late(KeyEvent e) {
    if (!_selectKeys.contains(e.logicalKey)) return false;
    if (e is! KeyDownEvent) {
      return e is KeyUpEvent
          ? _dropped.remove(e.logicalKey)
          : _dropped.contains(e.logicalKey);
    }
    _dropped.remove(e.logicalKey);
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null ||
        !ctx.mounted ||
        ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null ||
        !_coveredPage(ctx)) {
      return false;
    }
    _dropped.add(e.logicalKey);
    return true;
  }

  /// Whether something stands over the page of [context], or over the page
  /// its navigator is in.
  static bool _coveredPage(BuildContext context) {
    for (
      var route = ModalRoute.of(context);
      route != null;
      route = switch (route.navigator?.context) {
        final c? => ModalRoute.of(c),
        null => null,
      }
    ) {
      if (route.isActive && !route.isCurrent) return true;
    }
    return false;
  }

  void _remember() {
    if (!widget.enabled) return;
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (node == null || ctx == null || !ctx.mounted) return;
    final row = TvFocus.rowOf(ctx);
    if (row != null) _lastInRow[row] = node;
  }

  /// A page whose content changed size above or below the element the
  /// D-pad has just focused (Home's banner follows the focused title, rows
  /// load): that element is kept on screen, until focus moves on or the page
  /// is dragged (touch, a mouse wheel).
  bool _scrolled(ScrollNotification n) {
    final moved = _TvDirectionalFocusAction._moved;
    if (moved == null) return false;
    if (!moved.hasPrimaryFocus ||
        // A finger, a mouse wheel, the right stick of a gamepad.
        (n is UserScrollNotification && n.direction != ScrollDirection.idle) ||
        (n is ScrollStartNotification && n.dragDetails != null) ||
        (n is ScrollUpdateNotification && n.dragDetails != null)) {
      _TvDirectionalFocusAction._moved = null;
    }
    return false;
  }

  bool _contentChanged(ScrollMetricsNotification n) {
    final moved = _TvDirectionalFocusAction._moved;
    if (n.metrics.axis == Axis.vertical &&
        moved != null &&
        moved.hasPrimaryFocus) {
      _TvDirectionalFocusAction._keepInView(moved, 1);
    }
    return false;
  }

  /// Off a TV a held OK presses once too: Flutter's own Enter goes on, and a
  /// menu that a hold opened would be picked from at once. Esc closes the
  /// pages over the shell (BUG-320).
  static final _always = <ShortcutActivator, Intent>{
    for (final key in _ownBackKeys)
      SingleActivator(key, includeRepeats: false): const _PageBackIntent(),
    _Repeats(_selectKeys, inFields: false): const DoNothingIntent(),
  };

  static final _shortcuts = <ShortcutActivator, Intent>{
    ..._moves,
    for (final key in _ownBackKeys)
      SingleActivator(key, includeRepeats: false): const _TvBackIntent(),
    _Repeats(_selectKeys, inFields: false): const DoNothingIntent(),
    // Also in a text field: there Flutter's own Esc would close one dialog
    // after another.
    _Repeats(_ownBackKeys): const DoNothingIntent(),
  };

  /// Back that the engine does itself. On Android the Back key is left
  /// alone: the system turns it into its own, which also leaves the app.
  static final _ownBackKeys = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.gameButtonB,
    if (defaultTargetPlatform != TargetPlatform.android) ...{
      LogicalKeyboardKey.goBack,
      LogicalKeyboardKey.browserBack,
    },
  };

  static const _moves = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.arrowUp): _LeaveFieldIntent(
      TraversalDirection.up,
    ),
    SingleActivator(LogicalKeyboardKey.arrowDown): _LeaveFieldIntent(
      TraversalDirection.down,
    ),
    SingleActivator(LogicalKeyboardKey.arrowLeft): _LeaveFieldIntent(
      TraversalDirection.left,
    ),
    SingleActivator(LogicalKeyboardKey.arrowRight): _LeaveFieldIntent(
      TraversalDirection.right,
    ),
  };

  /// Always the same tree: a computer turns the TV mode on and off while
  /// pages are open (TV-005).
  @override
  Widget build(BuildContext context) {
    final on = widget.enabled;
    return NotificationListener<ScrollNotification>(
      onNotification: on ? _scrolled : null,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: on ? _contentChanged : null,
        child: Shortcuts(
          shortcuts: on ? _shortcuts : _always,
          child: Actions(
            actions: on
                ? <Type, Action<Intent>>{
                    DirectionalFocusIntent: _action,
                    _LeaveFieldIntent: _LeaveFieldAction(_action),
                    _TvBackIntent: _TvBackAction(),
                  }
                : <Type, Action<Intent>>{_PageBackIntent: _PageBackAction()},
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// A key that goes on because it is held.
class _Repeats extends ShortcutActivator {
  const _Repeats(this.keys, {this.inFields = true});

  final Set<LogicalKeyboardKey> keys;

  /// Also while a text field has the focus; there a held Enter is new lines.
  final bool inFields;

  @override
  Iterable<LogicalKeyboardKey> get triggers => keys;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      event is KeyRepeatEvent && (inFields || !_typing);

  static bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null &&
        context.mounted &&
        (context.widget is EditableText ||
            context.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  @override
  String debugDescribeKeys() => 'held'; // l10n-ignore
}

/// Back that neither the page nor the shell took.
class _TvBackIntent extends Intent {
  const _TvBackIntent();
}

/// Closes what the focus is in: a menu or a dialog that says how, or the
/// page itself, as the system's Back does. Pages over the shell (Now
/// Playing, the book player, a trailer) have nobody else to close them on a
/// gamepad: Flutter's own Esc is only for what a click beside it closes.
class _TvBackAction extends Action<_TvBackIntent> {
  static BuildContext? get _context {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) return null;
    // A text field has a DismissIntent of its own that takes the key and,
    // with no toolbar shown, closes nothing: begin above it.
    BuildContext from = context;
    if (context.widget is EditableText) return _parent(context);
    context.visitAncestorElements((e) {
      if (e.widget is! EditableText) return true;
      from = _parent(e) ?? e;
      return false;
    });
    return from;
  }

  static BuildContext? _parent(BuildContext context) {
    BuildContext? parent;
    context.visitAncestorElements((e) {
      parent = e;
      return false;
    });
    return parent;
  }

  static const _dismiss = DismissIntent();

  /// Closes the menu or the dialog the focus is in, if one says how.
  static bool dismiss() {
    final context = _context;
    final action = context == null ? null : _dismissOf(context);
    if (context == null || action == null) return false;
    Actions.of(context).invokeAction(action, _dismiss, context);
    return true;
  }

  static Action<DismissIntent>? _dismissOf(BuildContext context) {
    final action = Actions.maybeFind<DismissIntent>(context);
    if (action == null) return null;
    final enabled = action is ContextAction<DismissIntent>
        ? action.isEnabled(_dismiss, context)
        : action.isEnabled(_dismiss);
    return enabled ? action : null;
  }

  /// The navigator that has something to close, the nearest first.
  static NavigatorState? _navigatorOf(BuildContext context) {
    final near = Navigator.maybeOf(context);
    if (near == null) return null;
    if (near.canPop() ||
        ModalRoute.of(context)?.popDisposition ==
            RoutePopDisposition.doNotPop) {
      return near;
    }
    final root = Navigator.of(context, rootNavigator: true);
    return root.canPop() ? root : null;
  }

  /// Not when there is nothing to close: the key goes on to the system.
  @override
  bool isEnabled(_TvBackIntent intent) {
    final context = _context;
    return context != null &&
        (_dismissOf(context) != null || _navigatorOf(context) != null);
  }

  @override
  void invoke(_TvBackIntent intent) {
    if (dismiss()) return;
    final context = _context;
    if (context == null) return;
    unawaited(_navigatorOf(context)?.maybePop());
  }
}

/// Esc in a window, that neither the page nor the shell took.
class _PageBackIntent extends Intent {
  const _PageBackIntent();
}

/// Closes the page the focus is in, as the system's Back does: a title
/// opened from a notice or a link, Now Playing, the book player. Menus and
/// dialogs are left to Flutter's own Esc: in a window it does not close a
/// dialog that a click beside it does not close.
class _PageBackAction extends Action<_PageBackIntent> {
  static NavigatorState? get _navigator {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) return null;
    if (ModalRoute.of(context) is! PageRoute) return null;
    // An open menu lies over the page and has its route: it closes first, by
    // Flutter's own Esc or by the gamepad's Back (BUG-342).
    final above = _TvBackAction._context;
    if (above != null && _TvBackAction._dismissOf(above) != null) return null;
    return _TvBackAction._navigatorOf(context);
  }

  @override
  bool isEnabled(_PageBackIntent intent) => _navigator != null;

  @override
  void invoke(_PageBackIntent intent) => unawaited(_navigator?.maybePop());
}

/// Closes the menu the focus is in, or a dialog that a click beside it
/// closes. False when there is none: Back is then for the page.
bool closeFocusedMenu() => _TvBackAction.dismiss();

/// The last focused element of each row.
final _lastInRow = Expando<FocusNode>('tv-row-focus');

/// An arrow in a text field that has nowhere to move the caret: Up or
/// Down in a field of one line, Left at the start of the text, Right at
/// its end. The D-pad then leaves the field as any other element (a remote
/// has no other way out of a form field, or to the button beside it).
class _LeaveFieldIntent extends Intent {
  const _LeaveFieldIntent(this.direction);
  final TraversalDirection direction;
}

class _LeaveFieldAction extends Action<_LeaveFieldIntent> {
  _LeaveFieldAction(this._move);

  final _TvDirectionalFocusAction _move;

  @override
  bool isEnabled(_LeaveFieldIntent intent, [BuildContext? context]) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null || !ctx.mounted) return false;
    final field = ctx.widget is EditableText
        ? ctx.widget as EditableText
        : ctx.findAncestorWidgetOfExactType<EditableText>();
    if (field == null) return false;
    final value = field.controller.value;
    final caret = value.selection;
    return switch (intent.direction) {
      // A field of several lines with one line of text has nowhere to move
      // the caret either.
      TraversalDirection.up || TraversalDirection.down =>
        field.maxLines == 1 || !value.text.contains('\n'),
      TraversalDirection.left =>
        !caret.isValid || (caret.isCollapsed && caret.baseOffset == 0),
      TraversalDirection.right =>
        !caret.isValid ||
            (caret.isCollapsed && caret.baseOffset >= value.text.length),
    };
  }

  @override
  void invoke(_LeaveFieldIntent intent) =>
      _move.invoke(DirectionalFocusIntent(intent.direction));
}

/// The D-pad arrows: Up and Down by rows, Left and Right along the line.
/// Text fields keep their own action (the caret), which is nearer to them.
class _TvDirectionalFocusAction extends Action<DirectionalFocusIntent> {
  _TvDirectionalFocusAction(this._above);

  /// [TvFocusEngine.above] of now.
  final FocusNode? Function() _above;

  @override
  void invoke(DirectionalFocusIntent intent) {
    final from = FocusManager.instance.primaryFocus;
    if (from == null) return;
    TvFocus._moving = intent.direction;
    // A page just opened has focus on its scope, not on an element: any
    // arrow goes to its first element (Flutter's move would leave the page
    // for the one under it).
    if (from is FocusScopeNode) {
      final first = TvFocus.firstIn(from);
      if (first != null) {
        TvFocus._moving = null;
        FocusTraversalPolicy.defaultTraversalRequestFocusCallback(first);
        _tick();
        return;
      }
    }
    final vertical =
        intent.direction == TraversalDirection.up ||
        intent.direction == TraversalDirection.down;
    final FocusNode? to;
    if (vertical) {
      to = TvFocus.verticalTarget(from, intent.direction);
    } else {
      final (target, stay) = TvFocus.horizontalTarget(from, intent.direction);
      if (stay) {
        TvFocus._moving = null;
        return;
      }
      to = target;
    }
    final policy = switch (intent.direction) {
      TraversalDirection.down || TraversalDirection.right =>
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      _ => ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    };
    if (to == null) {
      final moved =
          !TvFocus._onlyPagesAbove(from, intent.direction) &&
          _insidePage(from, intent.direction);
      final above = _above();
      if (!moved &&
          intent.direction == TraversalDirection.up &&
          above != null &&
          (above.context?.mounted ?? false) &&
          above.canRequestFocus &&
          PopupRouteWatch.open.value == 0) {
        above.requestFocus();
      }
    } else {
      FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
        to,
        alignmentPolicy: policy,
      );
    }
    // Focus changes when the frame starts: then the new element is known.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      TvFocus._moving = null;
      final now = FocusManager.instance.primaryFocus;
      if (now == null || identical(now, from)) return;
      // Flutter's move at the edge of a page goes on in the parent scope,
      // where the pages under the open one still are (a settings page
      // over Settings): focus stays instead of going under the page.
      final ctx = now.context;
      if (ctx != null &&
          ctx.mounted &&
          !(ModalRoute.isCurrentOf(ctx) ?? true) &&
          (from.context?.mounted ?? false)) {
        from.requestFocus();
        return;
      }
      // Left and Right never leave the row: at its last card, with only the
      // padding left to scroll, Flutter's move went to the row below. A
      // neighbour found on the same line is no such move: the tools beside
      // a strip of tabs (BUG-822).
      final row = vertical || to != null || !(from.context?.mounted ?? false)
          ? null
          : TvFocus.rowOf(from.context!);
      if (row != null &&
          ctx != null &&
          ctx.mounted &&
          !identical(TvFocus.rowOf(ctx), row)) {
        from.requestFocus();
        return;
      }
      _moved = now;
      _up = intent.direction == TraversalDirection.up;
      _tick();
      _keepInView(now, 2);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Flutter's move. Past the edge of a page that lies over another one it
  /// would go on in the page under it, which scrolled back to its start and
  /// called the top bar over this one (BUG-694). Up still leaves for the bar.
  static bool _insidePage(FocusNode from, TraversalDirection direction) {
    final context = from.context;
    final scope = from.nearestScope;
    final route = context != null && context.mounted
        ? ModalRoute.of(context)
        : null;
    if (direction == TraversalDirection.up ||
        scope == null ||
        route == null ||
        route.isFirst) {
      return from.focusInDirection(direction);
    }
    final edge = scope.directionalTraversalEdgeBehavior;
    scope.directionalTraversalEdgeBehavior = TraversalEdgeBehavior.stop;
    try {
      return from.focusInDirection(direction);
    } finally {
      scope.directionalTraversalEdgeBehavior = edge;
    }
  }

  /// How many times the arrow that is held has repeated.
  static int _held = 0;

  /// Three steps are heard; a run along a shelf goes on in silence.
  static void _tick() {
    if (_held < 3) UiSounds.play(UiSound.focus);
  }

  /// The element the last D-pad move focused.
  static FocusNode? _moved;

  /// That move went up the page.
  static bool _up = false;

  /// A long page built lazily (Home) places the rows it builds again above
  /// the view by estimate and corrects them on the next layout, which moved
  /// a just focused element off the screen: it is scrolled into view again,
  /// at whichever edge it left, once the page has settled.
  static void _keepInView(FocusNode node, int frames) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = node.context;
      // Back to the start of the row is not undone by the move before it.
      if (!identical(node, _moved)) return;
      if (!node.hasPrimaryFocus || ctx == null || !ctx.mounted) return;
      for (final policy in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        unawaited(Scrollable.ensureVisible(ctx, alignmentPolicy: policy));
      }
      if (frames > 1) return _keepInView(node, frames - 1);
      if (TvSystemKeys.holds(node)) return;
      clearOfBar(node);
      wholeOnTv(node, up: _up);
    });
    WidgetsBinding.instance.scheduleFrame();
  }
}

abstract final class TvFocus {
  static TraversalDirection? _moving;

  /// Whether the focus moves now because of Up or Down, not because something
  /// asked for it.
  static bool get byRow =>
      _moving == TraversalDirection.up || _moving == TraversalDirection.down;

  /// Up or Down to [node], where a page knows better what is next.
  static void toRow(FocusNode node, TraversalDirection direction) {
    _moving = direction;
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      node,
      alignmentPolicy: direction == TraversalDirection.up
          ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
          : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    UiSounds.play(UiSound.focus);
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _moving = null)
      ..scheduleFrame();
  }

  /// The row [context] is in: the nearest horizontal Scrollable.
  static ScrollableState? rowOf(BuildContext context) {
    for (
      var s = Scrollable.maybeOf(context);
      s != null;
      s = Scrollable.maybeOf(s.context)
    ) {
      if (s.position.axis == Axis.horizontal) return s;
    }
    return null;
  }

  /// Where Up or Down goes from [from] on a page with rows, or null to
  /// leave the move to Flutter (no row on either side, nothing there).
  ///
  /// The target is in the nearest line of elements above (below), in the
  /// same focus scope: the row's remembered element when it is there,
  /// otherwise the one horizontally nearest to [from].
  ///
  /// The menu of the shell has the page in a scope of its own and shares its
  /// scope with the mini player over the page: the page is nearer, so Down
  /// goes there (BUG-287).
  static FocusNode? verticalTarget(FocusNode from, TraversalDirection dir) {
    final scope = from.nearestScope;
    final fromCtx = from.context;
    if (scope == null || fromCtx == null || !fromCtx.mounted) return null;
    final down = dir == TraversalDirection.down;
    final r = from.rect;
    // A focused card is scaled up (01 §4.2): its neighbours may overlap it.
    final slack = r.height * .15;
    final there = [
      for (final n in scope.traversalDescendants)
        if (!identical(n, from) &&
            n is! FocusScopeNode &&
            _shown(n) &&
            (n.context?.mounted ?? false) &&
            !n.rect.isEmpty &&
            (down
                ? n.rect.top >= r.bottom - slack &&
                      n.rect.center.dy > r.center.dy
                : n.rect.bottom <= r.top + slack &&
                      n.rect.center.dy < r.center.dy))
          n,
    ];
    FocusNode nearest(List<FocusNode> nodes) => nodes.reduce(
      (a, b) => down
          ? (b.rect.top < a.rect.top ? b : a)
          : (b.rect.bottom > a.rect.bottom ? b : a),
    );
    var candidates = [
      for (final n in there)
        if (identical(n.nearestScope, scope)) n,
    ];
    final inner = [
      if (down)
        for (final n in there)
          if (!identical(n.nearestScope, scope) &&
              (ModalRoute.isCurrentOf(n.context!) ?? true))
            n,
    ];
    if (candidates.isEmpty) {
      // From the menu to the page: a row keeps its place there too. Where
      // nothing is kept Flutter looks under the word.
      return inner.isEmpty ? null : _kept(inner, nearest(inner));
    }
    var near = nearest(candidates);
    if (down) {
      if (inner.isNotEmpty) {
        final first = nearest(inner);
        if (first.rect.top < near.rect.top) {
          candidates = inner;
          near = first;
        }
      }
    }
    final line = [
      for (final n in candidates)
        if (down
            ? n.rect.top < near.rect.center.dy
            : n.rect.bottom > near.rect.center.dy)
          n,
    ];
    final rows = <ScrollableState>{for (final n in line) ?rowOf(n.context!)};
    if (rowOf(fromCtx) == null && rows.isEmpty && !_intoList(fromCtx, near)) {
      return _pastChoices(from, near, line) ? near : null;
    }
    for (final row in rows) {
      final last = _lastInRow[row];
      if (last != null && line.any((n) => identical(n, last))) return last;
    }
    final x = r.center.dx;
    double gap(FocusNode n) => x < n.rect.left
        ? n.rect.left - x
        : x > n.rect.right
        ? x - n.rect.right
        : 0;
    line.sort((a, b) {
      final byGap = gap(a).compareTo(gap(b));
      if (byGap != 0) return byGap;
      return (a.rect.center.dx - x).abs().compareTo(
        (b.rect.center.dx - x).abs(),
      );
    });
    return line.first;
  }

  /// Rows of choices (`ComesToChosen`): tabs over a list, answers of a form.
  static final choices = <FocusNode>{};

  /// Whether Flutter's move would pass [line], a row of choices on the page of
  /// [from] with none of them right over or under it: from the far end of a
  /// grid Up went over the tabs to what is above them (BUG-825).
  static bool _pastChoices(
    FocusNode from,
    FocusNode near,
    List<FocusNode> line,
  ) {
    final r = from.rect;
    return near.ancestors.any(choices.contains) &&
        !line.any((n) => n.rect.left < r.right && n.rect.right > r.left) &&
        identical(
          Scrollable.maybeOf(from.context!, axis: Axis.vertical),
          Scrollable.maybeOf(near.context!, axis: Axis.vertical),
        );
  }

  /// The element a row beside [near] remembers, one of [nodes].
  static FocusNode? _kept(List<FocusNode> nodes, FocusNode near) {
    for (final n in nodes) {
      if (n.rect.top >= near.rect.center.dy) continue;
      final row = rowOf(n.context!);
      if (row != null && identical(_lastInRow[row], n)) return n;
    }
    return null;
  }

  /// Whether [to] is in a list that lies in the page scrolling round
  /// [from]: Flutter keeps to the children of the page itself and jumps
  /// over such a list (the queue between the line and its tabs).
  static bool _intoList(BuildContext from, FocusNode to) {
    final page = Scrollable.maybeOf(from, axis: Axis.vertical);
    var list = Scrollable.maybeOf(to.context!, axis: Axis.vertical);
    if (page == null || identical(list, page)) return false;
    while (list != null && !identical(list, page)) {
      list = Scrollable.maybeOf(list.context, axis: Axis.vertical);
    }
    return list != null;
  }

  /// Up from the menu: what was scrolled away over the screen is a page under
  /// the menu, not a place over it (BUG-764).
  static bool _onlyPagesAbove(FocusNode from, TraversalDirection dir) {
    final scope = from.nearestScope;
    final context = from.context;
    if (dir != TraversalDirection.up ||
        scope == null ||
        context == null ||
        !context.mounted) {
      return false;
    }
    final route = ModalRoute.of(context);
    var pages = false;
    for (final n in scope.traversalDescendants) {
      if (identical(n, from) ||
          n is FocusScopeNode ||
          !(n.context?.mounted ?? false) ||
          n.rect.isEmpty ||
          n.rect.center.dy >= from.rect.top) {
        continue;
      }
      if (identical(ModalRoute.of(n.context!), route)) return false;
      pages = true;
    }
    return pages;
  }

  /// Right over or under [r]: no more than its own height away, or with
  /// nothing of [others] between the two. Right from a song went past a whole
  /// row, up to the tabs of the music (BUG-763); from «Fix» of Health it did
  /// not go to the details, with only air between them (BUG-824).
  static bool _beside(Rect r, Rect n, Iterable<Rect> others) {
    final over = n.bottom <= r.top;
    final top = over ? n.bottom : r.bottom, bottom = over ? r.top : n.top;
    return bottom - top <= math.max(r.height, n.height) ||
        !others.any((o) => o.center.dy > top && o.center.dy < bottom);
  }

  /// Whether Left or Right has nowhere to go from [from]: a page of two
  /// columns may lead it into the other one.
  static bool endsHere(FocusNode from, TraversalDirection dir) =>
      horizontalTarget(from, dir) == (null, true);

  /// Where Left or Right goes from [from]: the nearest element of the same
  /// line, as on tvOS and Leanback, never a diagonal jump to another row
  /// (Flutter's fallback when the line ends). At the end of the line focus
  /// stays (`stay`); in a row that can still scroll that way, Flutter's own
  /// move builds and scrolls to its next element (null target).
  static (FocusNode?, bool stay) horizontalTarget(
    FocusNode from,
    TraversalDirection dir,
  ) {
    final scope = from.nearestScope;
    final fromCtx = from.context;
    if (scope == null || fromCtx == null || !fromCtx.mounted) {
      return (null, false);
    }
    final right = dir == TraversalDirection.right;
    final r = from.rect;
    final slack = r.width * .15;
    // The line: what overlaps the middle half of the element's height.
    final top = r.top + r.height / 4, bottom = r.bottom - r.height / 4;
    final line = [
      for (final n in scope.traversalDescendants)
        if (!identical(n, from) &&
            n is! FocusScopeNode &&
            _shown(n) &&
            identical(n.nearestScope, scope) &&
            !n.rect.isEmpty &&
            n.rect.top < bottom &&
            n.rect.bottom > top &&
            (right
                ? n.rect.left >= r.right - slack &&
                      n.rect.center.dx > r.center.dx
                : n.rect.right <= r.left + slack &&
                      n.rect.center.dx < r.center.dx))
          n,
    ];
    // What lies inside the element, as the ✕ of a song of the queue
    // (BUG-769).
    final inside = [
      if (right)
        for (final n in from.traversalDescendants)
          if (n is! FocusScopeNode &&
              _shown(n) &&
              !n.rect.isEmpty &&
              n.rect.center.dx > r.center.dx)
            n,
    ];
    if (line.isNotEmpty) {
      double gap(FocusNode n) =>
          right ? n.rect.left - r.right : r.left - n.rect.right;
      line.sort((a, b) {
        final byGap = gap(a).compareTo(gap(b));
        if (byGap != 0) return byGap;
        return (a.rect.center.dy - r.center.dy).abs().compareTo(
          (b.rect.center.dy - r.center.dy).abs(),
        );
      });
      // Two of them lie in the row: the nearer one first.
      if (!inside.contains(line.first)) return (line.first, false);
    }
    if (inside.isNotEmpty) {
      return (
        inside.reduce((a, b) => b.rect.left < a.rect.left ? b : a),
        false,
      );
    }
    // And from there back out: to the row, not to the page round it.
    if (!right) {
      for (final n in from.ancestors) {
        if (n is FocusScopeNode) break;
        if (n.canRequestFocus &&
            !n.skipTraversal &&
            n.rect.height < r.height * 4) {
          return (n, false);
        }
      }
    }
    final row = rowOf(fromCtx);
    // Off a row the line's end is no trap: the nearest element that way on
    // the page, above or below («Try the demo» left of «Get started»), or
    // nothing (Flutter's move would leave the page for the menu).
    if (row == null) {
      final page = [
        for (final n in scope.traversalDescendants)
          if (n is! FocusScopeNode &&
              _shown(n) &&
              identical(n.nearestScope, scope) &&
              !n.rect.isEmpty)
            n.rect,
      ];
      final aside = [
        for (final n in scope.traversalDescendants)
          if (!identical(n, from) &&
              n is! FocusScopeNode &&
              _shown(n) &&
              identical(n.nearestScope, scope) &&
              !n.rect.isEmpty &&
              // Tabs over a list are entered by Up, not askew from the
              // end of its line.
              !n.ancestors.any(choices.contains) &&
              _beside(r, n.rect, page) &&
              (right
                  ? n.rect.left >= r.right - slack
                  : n.rect.right <= r.left + slack))
            n,
      ];
      if (aside.isEmpty) return (null, true);
      double distance(FocusNode n) =>
          (n.rect.center - r.center).distanceSquared;
      return (aside.reduce((a, b) => distance(b) < distance(a) ? b : a), false);
    }
    if (row.position.hasContentDimensions) {
      final p = row.position;
      final forward = right == (p.axisDirection == AxisDirection.right);
      final more = forward
          ? p.pixels < p.maxScrollExtent - .5
          : p.pixels > p.minScrollExtent + .5;
      if (more) return (null, false);
    }
    return (null, true);
  }

  /// Back on TV (01 §4.2): when focus is in a row scrolled away from its
  /// start, scrolls the row back and focuses its first element. Returns
  /// false when there is no row or it is at its start (all of a short row
  /// is in view); Back then goes on (a page back, or the menu).
  static bool backToRowStart() {
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (node == null || ctx == null || !ctx.mounted) return false;
    final row = rowOf(ctx);
    final scope = node.nearestScope;
    if (row == null || scope == null) return false;
    final p = row.position;
    final startAtMin = _readingStartIsMin(row);
    final start = startAtMin ? p.minScrollExtent : p.maxScrollExtent;
    if (!p.hasContentDimensions || (p.pixels - start).abs() < .5) {
      return false;
    }
    _TvDirectionalFocusAction._moved = null;
    p.jumpTo(start);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The focused element may be gone with the scroll: its scope stays.
      if (row.mounted) _firstOf(row, scope)?.requestFocus();
    });
    WidgetsBinding.instance.scheduleFrame();
    return true;
  }

  /// The first element of [scope] in reading order (top, then start of
  /// the line), or null when it has none.
  static FocusNode? firstIn(FocusScopeNode scope) {
    final nodes = [
      for (final n in scope.traversalDescendants)
        if (n is! FocusScopeNode &&
            _shown(n) &&
            (n.context?.mounted ?? false) &&
            !n.rect.isEmpty)
          n,
    ];
    if (nodes.isEmpty) return null;
    final ctx = scope.context;
    final ltr =
        ctx == null ||
        (Directionality.maybeOf(ctx) ?? TextDirection.ltr) == TextDirection.ltr;
    return nodes.reduce((a, b) {
      if ((a.rect.top - b.rect.top).abs() > 1) {
        return b.rect.top < a.rect.top ? b : a;
      }
      return (ltr ? b.rect.left < a.rect.left : b.rect.right > a.rect.right)
          ? b
          : a;
    });
  }

  /// What stands right under [from] on its page, the nearest to its middle;
  /// the last thing over it where nothing is under.
  static FocusNode? below(FocusNode from) {
    final scope = from.nearestScope;
    if (scope == null) return null;
    final r = from.rect;
    final there = [
      for (final n in scope.traversalDescendants)
        if (!identical(n, from) &&
            n is! FocusScopeNode &&
            n.canRequestFocus &&
            _shown(n) &&
            (n.context?.mounted ?? false) &&
            !n.rect.isEmpty)
          n,
    ];
    final under = [
      for (final n in there)
        if (n.rect.top >= r.bottom) n,
    ];
    if (under.isEmpty) return there.lastOrNull;
    final next = under.reduce((a, b) => b.rect.top < a.rect.top ? b : a);
    return under
        .where((n) => n.rect.top < next.rect.center.dy)
        .reduce(
          (a, b) =>
              (b.rect.center.dx - r.center.dx).abs() <
                  (a.rect.center.dx - r.center.dx).abs()
              ? b
              : a,
        );
  }

  /// The first element of [row] in reading order among those built.
  static FocusNode? _firstOf(ScrollableState row, FocusScopeNode scope) {
    final nodes = [
      for (final n in scope.traversalDescendants)
        if (n is! FocusScopeNode &&
            _shown(n) &&
            (n.context?.mounted ?? false) &&
            !n.rect.isEmpty &&
            identical(rowOf(n.context!), row))
          n,
    ];
    if (nodes.isEmpty) return null;
    final ltr =
        (Directionality.maybeOf(row.context) ?? TextDirection.ltr) ==
        TextDirection.ltr;
    return nodes.reduce(
      (a, b) => (ltr ? b.rect.left < a.rect.left : b.rect.right > a.rect.right)
          ? b
          : a,
    );
  }

  /// The remote comes to [node] when it enters its row for the first time:
  /// not to the card that happens to be under where it came from.
  static void beginRowAt(FocusNode node) {
    final ctx = node.context;
    final row = ctx == null || !ctx.mounted ? null : rowOf(ctx);
    if (row != null) _lastInRow[row] ??= node;
  }

  /// Whether [n] is laid out where its rect says: an element a list keeps
  /// alive after scrolling it away keeps the rect it had on screen.
  static bool _shown(FocusNode n) {
    if (!(n.context?.mounted ?? false)) return false;
    for (
      RenderObject? o = n.context!.findRenderObject();
      o != null;
      o = o.parent
    ) {
      final data = o.parentData;
      if (data is SliverMultiBoxAdaptorParentData && data.keptAlive) {
        return false;
      }
    }
    return true;
  }

  static bool _readingStartIsMin(ScrollableState row) {
    final text = Directionality.maybeOf(row.context) ?? TextDirection.ltr;
    return row.position.axisDirection == textDirectionToAxisDirection(text);
  }
}
