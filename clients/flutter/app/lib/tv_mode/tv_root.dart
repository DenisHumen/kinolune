// SPDX-License-Identifier: MPL-2.0
//
// The frame of the TV mode (DSN-061, docs/design/tv-mode.md 3.2): it stands
// inside the canvas (TvModeScale) and around every navigator. Under the
// pages is the one light of the room, over them the places of what belongs
// to no page: messages, the keyboard, the quick menu, the idle screen, the
// curtain of the way in and out.
//
// Outside the TV mode it is only the app, in the same place of the tree:
// entering and leaving keeps every page.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';
import 'keyboard/tv_keyboard.dart';
import 'keyboard/tv_system_keys.dart';
import 'tv_input_signal.dart';
import 'tv_light_controller.dart';
import 'tv_quality.dart';

/// A place over all pages, from the lowest to the highest.
enum TvSlot {
  /// Short messages. They never take the focus.
  notice(modal: false),

  /// What a page lets choose from (DSN-066).
  sheet,

  /// The quick menu.
  quickMenu,

  /// The idle screen.
  ambient,

  /// The curtain between the window and the TV mode.
  curtain;

  const TvSlot({this.modal = true});

  /// It has the remote while it is there: the page under it takes no key and
  /// gets its focus back in the same place.
  final bool modal;
}

class _Shown {
  _Shown(this.builder, this.onBack, TvSlot slot)
    : scope = slot.modal
          ? FocusScopeNode(debugLabel: 'tv-slot-${slot.name}')
          : null;

  WidgetBuilder builder;
  bool Function()? onBack;
  final FocusScopeNode? scope;
}

class TvRoot extends StatefulWidget {
  const TvRoot({
    super.key,
    required this.enabled,
    this.locked = false,
    this.keys = false,
    this.quality,
    required this.child,
  });

  /// The app looks as on a TV now.
  final bool enabled;

  /// App Lock covers the pages. It is one of them, so nothing may stand over
  /// it: what is open closes, and nothing opens until the PIN.
  final bool locked;

  /// Text is typed with our keyboard: a computer (DSN-070). A TV box has the
  /// system's.
  final bool keys;

  /// Times the frames while the mode is on (DSN-062).
  final TvQuality? quality;
  final Widget child;

  /// The frame around [context]; null outside the TV mode.
  static TvRootState? maybeOf(BuildContext context) {
    final state = context.findAncestorStateOfType<TvRootState>();
    return state != null && state.widget.enabled ? state : null;
  }

  @override
  State<TvRoot> createState() => TvRootState();
}

class TvRootState extends State<TvRoot> with TickerProviderStateMixin {
  /// The lamp of the room; there while the TV mode is.
  TvLightController? get light => _light;
  TvLightController? _light;
  AnimationController? _clock;

  /// The keyboard on the screen, over the pages and under what opens over
  /// them.
  TvKeyboard? _keyboard;
  TvSystemKeys? _systemKeys;

  final _shown = <TvSlot, _Shown>{};

  /// Where the remote was before the lowest modal place opened.
  FocusNode? _before;

  /// Whether the pages under this say that they take the system's «Back».
  bool _pagesTakeBack = false;

  @override
  void initState() {
    super.initState();
    if (widget.enabled) _enter();
  }

  @override
  void didUpdateWidget(TvRoot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.locked && !oldWidget.locked) {
      for (final slot in [..._shown.keys]) {
        _close(slot);
      }
      // What was typed is for the page under the lock.
      _keyboard?.close();
      // The lock takes the focus itself.
      _before = null;
      _tellBack();
    }
    if (widget.keys != oldWidget.keys && widget.enabled) _setKeyboard();
    if (widget.enabled == oldWidget.enabled) return;
    widget.enabled ? _enter() : _leave();
    _time();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Told again when the window gets another size.
    MediaQuery.maybeSizeOf(context);
    _time();
  }

  void _time() {
    final quality = widget.quality;
    if (quality == null) return;
    if (!widget.enabled) return quality.stop();
    final size = View.of(context).physicalSize;
    quality.start(size.width, size.height);
  }

  void _enter() {
    TvInputSignal.instance.attach();
    _light = TvLightController()
      ..clock = _clock = AnimationController(vsync: this);
    _setKeyboard();
  }

  void _setKeyboard({bool leaving = false}) {
    final wanted = widget.keys && !leaving;
    _systemKeys?.dispose();
    _systemKeys = wanted || leaving ? null : TvSystemKeys();
    if (wanted == (_keyboard != null)) return;
    final old = _keyboard;
    _keyboard = wanted ? TvKeyboard() : null;
    TvKeyboard.current.value = _keyboard;
    // Its panel is still in the tree until this frame is built.
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _leave() {
    TvInputSignal.instance.detach();
    _setKeyboard(leaving: true);
    for (final slot in [..._shown.keys]) {
      _close(slot);
    }
    final light = _light, clock = _clock;
    _light = null;
    _clock = null;
    // The pages let go of it while this frame is built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      light?.dispose();
      clock?.dispose();
    });
  }

  bool shows(TvSlot slot) => _shown.containsKey(slot);

  TvSlot? get _topModal =>
      TvSlot.values.reversed.where((s) => s.modal && shows(s)).firstOrNull;

  /// Puts [builder] into [slot]; what was there gives way. The focus goes to
  /// what is `autofocus` in it. [onBack] is asked first when «Back» is
  /// pressed and answers whether it took it; else the place closes. False
  /// where nothing may open.
  bool show(TvSlot slot, WidgetBuilder builder, {bool Function()? onBack}) {
    if (!widget.enabled || widget.locked) return false;
    if (_topModal == null && slot.modal) {
      _before = FocusManager.instance.primaryFocus;
    }
    final there = _shown[slot];
    setState(() {
      if (there != null) {
        there
          ..builder = builder
          ..onBack = onBack;
      } else {
        _shown[slot] = _Shown(builder, onBack, slot);
      }
    });
    if (slot.modal && there == null) {
      _refocus();
      _tellBack();
    }
    return true;
  }

  void hide(TvSlot slot) {
    if (!shows(slot)) return;
    final top = _topModal == slot;
    setState(() => _close(slot));
    if (!slot.modal) return;
    if (top) _refocus();
    _tellBack();
  }

  void _close(TvSlot slot) {
    final gone = _shown.remove(slot);
    // Its widgets are still in the tree until this frame is built.
    WidgetsBinding.instance.addPostFrameCallback((_) => gone?.scope?.dispose());
  }

  /// To the highest place that has the remote, else back to the page.
  void _refocus() {
    final top = _topModal;
    if (top != null) {
      final scope = _shown[top]!.scope!;
      // What is `autofocus` in it takes the focus right after the frame.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => scheduleMicrotask(() {
          if (!mounted || _topModal != top) return;
          if (scope.hasFocus && !scope.hasPrimaryFocus) return;
          // One that opened under another place never had it.
          (scope.focusedChild ??
                  scope.traversalDescendants.firstOrNull ??
                  scope)
              .requestFocus();
        }),
      );
      return;
    }
    final before = _before;
    _before = null;
    // Not in this build: the page takes the focus again only after it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_topModal != null || before == null) return;
      if (before.context?.mounted ?? false) before.requestFocus();
    });
  }

  /// «Back» of the remote, the gamepad or the system: one step of the ladder
  /// (tv-mode.md 5.2) for what is over the pages. True when it was taken.
  bool handleBack() {
    final top = _topModal;
    if (!widget.enabled || top == null) return false;
    if (_shown[top]!.onBack?.call() ?? false) return true;
    hide(top);
    return true;
  }

  static final _backKeys = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.gameButtonB,
  };

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (!_backKeys.contains(event.logicalKey)) return KeyEventResult.ignored;
    // One step a press; the rest of it is not for the page below.
    if (event is KeyDownEvent) handleBack();
    return KeyEventResult.handled;
  }

  /// Android closes the app by itself on «Back» when nobody says that it is
  /// needed; a page at its root says so, an open place needs it all the same.
  bool _onNavigation(NavigationNotification n) {
    _pagesTakeBack = n.canHandlePop;
    return _topModal != null && !n.canHandlePop;
  }

  void _tellBack() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    NavigationNotification(canHandlePop: _topModal != null || _pagesTakeBack)
        .dispatch(context);
  });

  @override
  void dispose() {
    widget.quality?.stop();
    if (widget.enabled) TvInputSignal.instance.detach();
    _systemKeys?.dispose();
    if (_keyboard case final k?) {
      if (identical(TvKeyboard.current.value, k)) {
        TvKeyboard.current.value = null;
      }
      k.dispose();
    }
    for (final s in _shown.values) {
      s.scope?.dispose();
    }
    _light?.dispose();
    _clock?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final light = _light;
    return TvLightScope(
      light: light,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Always there: the pages keep their place in the tree.
          light == null
              ? const SizedBox.shrink()
              : RepaintBoundary(
                  key: const ValueKey('tv-light'),
                  child: CustomPaint(
                    painter: TvLightPainter(light: light, base: KColors.bgBase),
                  ),
                ),
          // BUG-736: the key keeps them when the light or a slot comes or goes.
          // Built anew, they left a Mac without its menus in the TV mode.
          NotificationListener<NavigationNotification>(
            key: const ValueKey('tv-pages'),
            onNotification: _onNavigation,
            child: ExcludeFocus(
              excluding: _topModal != null,
              child: widget.child,
            ),
          ),
          for (final slot in TvSlot.values) ...[
            if (slot == TvSlot.sheet)
              if (_keyboard case final keyboard?)
                Material(
                  key: const ValueKey('tv-keyboard-place'),
                  type: MaterialType.transparency,
                  child: ExcludeFocus(
                    child: TvKeyboardPanel(keyboard: keyboard),
                  ),
                ),
            if (_shown[slot] case final shown?)
              KeyedSubtree(
                key: ValueKey('tv-slot-${slot.name}'),
                child: _place(slot, shown),
              ),
          ],
        ],
      ),
    );
  }

  Widget _place(TvSlot slot, _Shown shown) {
    final content = Material(
      type: MaterialType.transparency,
      child: Builder(builder: shown.builder),
    );
    final scope = shown.scope;
    if (scope == null) return ExcludeFocus(child: content);
    return ExcludeFocus(
      excluding: slot != _topModal,
      child: FocusScope(
        node: scope,
        autofocus: true,
        onKeyEvent: _onKey,
        child: FocusTraversalGroup(child: content),
      ),
    );
  }
}
