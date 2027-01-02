// SPDX-License-Identifier: MPL-2.0
//
// The focus engine visual (01 §4.2): a focused element scales up (posters
// ~1.10, cards ~1.08 on TV), gets a soft glow and drop shadow and a moving
// specular "light" (parallax-light). Desktop hover uses a gentler version,
// phones get a press effect (scale 0.97) instead.
//
// Reduce Motion (DSN-013, 01 §4.7): the OS flag or the app setting, read
// through PaMotion — no scale, no breathing light and no light following
// the pointer (no parallax or tilt); focus still shows by its border, glow
// and a still light.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaEdgeLight,
        PaLight,
        PaLightScope,
        PaMoonRing,
        PaMotion,
        PaSpectralDecoration,
        PaTokens;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_player/pa_player.dart' show MinTapTarget;

import '../platform/key_press.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/tv_input_signal.dart';
import 'key_hold.dart';
import 'popup_route_watch.dart';
import 'tv_idle.dart';

export 'key_hold.dart' show kLongSelect;

/// Whether the last thing the person used was a key (UI-081): on an iPad with
/// a keyboard the focus ring shows after a key and goes at the first touch or
/// click. [KeepFocusVisible] keeps it, on iOS only: a computer has
/// [KFocusLook], a TV always shows the ring, a touch screen of Android never
/// did.
abstract final class KeyboardFocus {
  static final ValueNotifier<bool> _shown = ValueNotifier(false);

  static ValueListenable<bool> get shown => _shown;

  static bool get _platform => defaultTargetPlatform == TargetPlatform.iOS;

  /// One tree may come before the other has gone.
  static int _users = 0;

  static void _attach() {
    if (_users++ > 0) return;
    HardwareKeyboard.instance.addHandler(_onKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  static void _detach() {
    if (--_users > 0) return;
    HardwareKeyboard.instance.removeHandler(_onKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _shown.value = false;
  }

  /// A modifier alone moves nothing: ⌘ is held to see the shortcuts.
  static final _modifiers = <LogicalKeyboardKey>{
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.capsLock,
    LogicalKeyboardKey.fn,
  };

  static bool _onKey(KeyEvent e) {
    if (e is KeyDownEvent && !_modifiers.contains(e.logicalKey)) {
      _shown.value = true;
    }
    return false;
  }

  static void _onPointer(PointerEvent e) {
    if (e is PointerDownEvent) _shown.value = false;
  }
}

class KFocusable extends StatefulWidget {
  const KFocusable({
    super.key,
    required this.builder,
    this.onActivate,
    this.onFocusChange,
    this.focusScale,
    this.radius,
    this.autofocus = false,
    this.focusNode,
    this.semanticLabel,
    this.ownNode = false,
    this.light = true,
    this.onContextMenu,
    this.selected,
    this.toggled,
    this.disabled = false,
    this.focusable = true,
    this.haptic = HapticEvent.tap,
    this.lift = false,
    this.onHighlightChange,
    this.shadow = true,
    this.frame = true,
    this.below,
    this.centred = false,
    this.clip = true,
  });

  /// Cut the element to its rounded shape; off where a tag stands over the
  /// edge of a picture that is round by itself.
  final bool clip;

  /// The element stands over the middle of [below] (a round picture and its
  /// name), not over its start.
  final bool centred;

  final Widget Function(BuildContext context, bool focused) builder;

  /// Under the element and part of it for taps, focus, scrolling into view
  /// and screen readers, but outside its lift, frame and shadow: the caption
  /// of a card (BUG-205). It looks the same with and without focus.
  final Widget? below;

  /// A card of redesign v2 (DSN-030, palette-v2 «Поведение карточек»): the
  /// mouse pointer lifts it as fully as the remote's focus (scale and
  /// shadow), not half-way.
  final bool lift;

  /// The card is highlighted or no longer: a mouse pointer over it, or its
  /// focus shown by a remote or keyboard (not by a tap or click).
  final ValueChanged<bool>? onHighlightChange;

  /// Cast the focus shadow and glow; off for flat rows inside a glass panel
  /// (settings), where the panel clips them into a dark band (DSN-029).
  final bool shadow;

  /// Draw the line round the element in focus; off where something else
  /// shows the focus (the lens of the navigation, DSN-053).
  final bool frame;
  final VoidCallback? onActivate;

  /// Long press, right click or the menu key (UI-008), or holding OK /
  /// Select on a remote (TV-002, QA-015); the global position of the
  /// pointer, or the centre of the element for a key.
  final ValueChanged<Offset>? onContextMenu;
  final ValueChanged<bool>? onFocusChange;
  final double? focusScale;
  final double? radius;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? semanticLabel;

  /// Its own item for screen readers. Off for the cards, which are one item
  /// together with their caption; on for the buttons, which would take the
  /// texts beside them into their label (BUG-384).
  final bool ownNode;

  /// Draw the specular light overlay (cards/posters; off for text buttons).
  final bool light;

  /// Selected state for screen readers (a navigation item, a chosen chip);
  /// null when the element is not selectable.
  final bool? selected;

  /// On or off of a switch, for screen readers; null when it is not one.
  /// A switch is not a «button» too: Flutter's bridge for Windows and macOS
  /// would drop its state (BUG-190).
  final bool? toggled;

  /// A button that does nothing now: a screen reader still calls it a button
  /// and says it is dimmed (BUG-338).
  final bool disabled;

  /// False for a row that only holds other focusable controls: the row
  /// itself is then no Tab stop (UI-021: Shift+Tab got stuck on a row
  /// around its own buttons).
  final bool focusable;

  /// What a tap on the touch screen feels like (UI-062): a button by
  /// default, [HapticEvent.cardTap] on posters and cards; null when the
  /// action plays its own (a switch). A long press with a context menu
  /// plays [HapticEvent.longPress]. Keys and the remote play nothing.
  final HapticEvent? haptic;

  @override
  State<KFocusable> createState() => _KFocusableState();
}

class _KFocusableState extends State<KFocusable>
    with SingleTickerProviderStateMixin {
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;
  bool _highlighted = false;

  /// The focus as it is drawn: on a computer only once a key moved it, so a
  /// page opened with the mouse shows no ring (DSN-053).
  bool get _focusShown => _focused && KFocusLook.of(context);

  void _setHover(bool h) {
    if (h == _hovered || !mounted) return;
    setState(() => _hovered = h);
    _syncHighlight();
  }

  /// Tells [KFocusable.onHighlightChange] about a change of the highlight.
  void _syncHighlight() {
    final keyboard =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final h = _hovered || (_focused && keyboard);
    if (h == _highlighted) return;
    _highlighted = h;
    widget.onHighlightChange?.call(h);
  }

  /// The card of a TV that has the focus: it is the lamp of the screen, the
  /// others step back into the dark (DSN-053). Null: none, all are lit.
  static final _lamp = ValueNotifier<Object?>(null);

  void _light(bool on) {
    if (on) {
      _lamp.value = this;
    } else if (identical(_lamp.value, this)) {
      _lamp.value = null;
    }
  }

  Offset _pointer = _stillLight;

  /// Until the light rests ([_live]).
  Timer? _rest;

  /// Held OK / Select (QA-015): a short press activates on release, a long
  /// one opens the context menu.
  late final _hold = KeyHold(
    onPress: () => widget.onActivate?.call(),
    onHold: () {
      if (mounted) _openContextMenuAtCentre();
    },
  );
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3200),
  );

  @override
  void initState() {
    super.initState();
    TvIdle.idle.addListener(_onIdle);
    KeyboardFocus.shown.addListener(_onKeyboardFocus);
  }

  void _onKeyboardFocus() {
    if (mounted && _focused) setState(() {});
  }

  /// TV-003: the idle dim changes the look of TV elements only.
  void _onIdle() {
    if (mounted && KDensity.of(context).isTv) setState(() {});
  }

  @override
  void dispose() {
    TvIdle.idle.removeListener(_onIdle);
    KeyboardFocus.shown.removeListener(_onKeyboardFocus);
    _uncover();
    _hold.cancel();
    _settle();
    _breath.dispose();
    if (identical(_lamp.value, this)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _light(false));
    }
    super.dispose();
  }

  /// The routes that the navigators of this page are in, while one of them is
  /// covered: what tells when the window or the page over it has gone.
  Listenable? _cover;

  /// Whether the element may take the focus by itself. A page under another
  /// one, or under a window of the whole app, still reads its data: what came
  /// first there took the focus from what is on top (BUG-820, BUG-821). It
  /// gets its turn when the page is back.
  bool _mayAutofocus(BuildContext context) {
    final own = ModalRoute.of(context);
    var covered = own != null && !own.isCurrent;
    final outer = <Listenable>[];
    for (var at = own?.navigator?.context; at != null && at.mounted;) {
      final route = ModalRoute.of(at);
      if (route == null) break;
      if (!route.isCurrent) {
        covered = true;
        outer
          ..add(PopupRouteWatch.open)
          ..addAll([?route.secondaryAnimation]);
      }
      at = route.navigator?.context;
    }
    _uncover();
    if (outer.isNotEmpty) {
      _cover = Listenable.merge(outer)..addListener(_coverChanged);
    }
    return !covered;
  }

  void _uncover() {
    _cover?.removeListener(_coverChanged);
    _cover = null;
  }

  void _coverChanged() {
    if (!mounted) return;
    // A page that goes tells of it while the app is being built.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _openContextMenuAtCentre() {
    final box = context.findRenderObject() as RenderBox?;
    if (widget.onContextMenu != null && box != null && box.hasSize) {
      widget.onContextMenu!(box.localToGlobal(box.size.center(Offset.zero)));
    }
  }

  /// OK / Select / Enter / A on an element with a context menu: activates
  /// on release, or opens the menu once held for [kLongSelect]. Other keys
  /// go on to the shortcuts.
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (widget.onContextMenu == null ||
        !widget.focusable ||
        !_activateKeys.contains(e.logicalKey)) {
      return KeyEventResult.ignored;
    }
    _hold.handle(e);
    return KeyEventResult.handled;
  }

  void _setFocus(bool f) {
    if (!f) _hold.cancel();
    setState(() => _focused = f);
    widget.onFocusChange?.call(f);
    _syncHighlight();
    final d = KDensity.of(context);
    if (d.isTv && widget.lift) _light(f);
    if (f && d.isTv && widget.light) {
      TvInputSignal.instance.addListener(_live);
      _live();
    } else {
      _settle();
    }
  }

  /// The light of the focused element drifts while somebody holds the remote
  /// and rests after it, as the ring does (DSN-062). A TV always has a focus:
  /// a light without rest would draw the whole night (DSN-074).
  void _live() {
    if (!mounted || _reduceMotion) return;
    _rest?.cancel();
    _rest = Timer(tvIdleAfter, _breath.stop);
    if (!_breath.isAnimating) _breath.repeat(reverse: true);
  }

  void _settle() {
    TvInputSignal.instance.removeListener(_live);
    _rest?.cancel();
    _rest = null;
    _breath.stop();
  }

  void _tap() {
    final haptic = widget.haptic;
    if (haptic != null) Haptics.play(haptic);
    widget.onActivate?.call();
  }

  bool get _reduceMotion => PaMotion.of(context).reduceMotion;

  /// Where the light sits when it does not move (Reduce Motion).
  static const _stillLight = Offset(.3, .2);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce Motion switched on while focused: stop the breathing light.
    if (_reduceMotion && _breath.isAnimating) {
      _rest?.cancel();
      _breath.stop();
    }
  }

  Widget _withBelow(Widget element) => switch (widget.below) {
    null => element,
    final below => Column(
      crossAxisAlignment: widget.centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [element, below],
    ),
  };

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final motion = PaMotion.of(context);
    final still = motion.reduceMotion;
    final focused = _focusShown;
    final active = focused || _hovered;
    final lifted = focused || (widget.lift && _hovered);
    final rawScale = _pressed
        ? .97
        : lifted
        ? (widget.focusScale ?? d.focusScaleCard)
        : _hovered
        ? 1 + ((widget.focusScale ?? d.focusScaleCard) - 1) * .5
        : 1.0;
    // TV-003: idle on a TV — the focused element grows 2 % more, the rest
    // fades (below). A row that does not grow under focus fills its panel
    // and would leave it (DSN-054).
    final idle = d.isTv && TvIdle.idle.value;
    final scale = motion.scale(
      idle && focused && rawScale > 1 ? rawScale * tvIdleFocusBoost : rawScale,
    );
    final radius = BorderRadius.circular(widget.radius ?? d.cardRadius);
    // DSN-030: a lifted card casts the token shadow (`card.focus.shadow`).
    final showShadow =
        widget.shadow && !d.isPhone && (focused || (widget.lift && _hovered));

    // BUG-205, ADR-0258 (K14), DSN-053: one form of focus everywhere — a
    // full line of white light, split at its two crescents, that stands off
    // the element by a dark gap, so it reads on a white button and on a
    // white poster. Tokens are for 1920×1080, the TV density draws them at
    // half size. A card under the pointer gets the light on its rim instead.
    final ring = widget.lift && d.isTv;
    const ringGap = PaTokens.focusRingGap / 2;
    final pill = (widget.radius ?? 0) >= 100;
    // UI-081: on a phone or an iPad only after a key of a keyboard.
    final focusEdge =
        focused && (!d.isPhone || KeyboardFocus.shown.value) && widget.frame;
    final hoverEdge =
        !focusEdge && widget.lift && widget.light && _hovered && !d.isPhone;
    final edge = PaSpectralDecoration(
      radius: widget.radius ?? d.cardRadius,
      light: hoverEdge ? PaEdgeLight.lit : PaEdgeLight.focus,
      opacity: focusEdge || hoverEdge ? 1 : 0,
      gap: hoverEdge || !widget.shadow
          ? 0
          : pill
          ? ringGap + 2.5
          : ringGap + (ring ? 1.5 : 1),
      scale: d.isTv ? 1.25 : 1,
      towards: hoverEdge && !still
          ? Offset(_pointer.dx * 2 - 1, _pointer.dy * 2 - 1)
          : PaLight.rest,
      // A flat row in a panel: a plain line inside it, nothing to clip.
      quiet: !widget.shadow || PaSpectralDecoration.quietOf(context),
      dark: PaSpectralDecoration.darkOf(context),
    );

    final content = AnimatedBuilder(
      animation: _breath,
      builder: (context, child) {
        // Light drifts slowly on TV (no touchpad tilt), follows the pointer on desktop.
        final t = Curves.easeInOut.transform(_breath.value);
        final light = still
            ? _stillLight
            : d.isTv
            ? Offset(.15 + .5 * t, .1 + .15 * math.sin(t * math.pi))
            : _pointer;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            child!,
            if (d.isTv && widget.lift)
              Positioned.fill(
                child: IgnorePointer(
                  // A veil, not an opacity: no layer of its own on a weak TV.
                  child: ValueListenableBuilder<Object?>(
                    valueListenable: _lamp,
                    builder: (context, lamp, _) => AnimatedContainer(
                      duration: motion.duration(KMotion.focus),
                      color: KColors.bgBase.withValues(
                        alpha: lamp == null || identical(lamp, this) ? 0 : .34,
                      ),
                    ),
                  ),
                ),
              ),
            if (widget.light)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: active ? 1 : 0,
                    duration: motion.duration(KMotion.focus),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        gradient: RadialGradient(
                          center: Alignment(light.dx * 2 - 1, light.dy * 2 - 1),
                          radius: 1.1,
                          colors: [
                            KColors.onArt.withValues(alpha: focused ? .16 : .1),
                            KColors.onArt.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
      child: widget.builder(context, active),
    );

    // UI-021: on touch screens the target is at least 48×48 even when the
    // drawn element is smaller (chips, capsule buttons).
    return MinTapTarget(
      enabled: d.isPhone && widget.onActivate != null,
      ownNode: widget.ownNode,
      child: Semantics(
        button:
            (widget.onActivate != null || widget.disabled) &&
            widget.toggled == null,
        // BUG-324: iOS calls a switch without it «dimmed».
        enabled: widget.disabled
            ? false
            : widget.toggled == null
            ? null
            : widget.onActivate != null,
        toggled: widget.toggled,
        selected: widget.selected,
        label: widget.semanticLabel,
        // Sees the key events of the detector's node first only for the
        // activate keys it leaves out when there is a context menu.
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: FocusableActionDetector(
            focusNode: widget.focusNode,
            autofocus: widget.autofocus && _mayAutofocus(context),
            enabled: widget.focusable,
            onShowFocusHighlight: (_) {},
            onFocusChange: _setFocus,
            mouseCursor: widget.onActivate != null
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            // With a context menu the activate keys go to [_onKey] (a long
            // press of OK opens the menu); without one they activate here.
            shortcuts: widget.onContextMenu == null
                ? _activateShortcuts
                : _menuShortcuts,
            actions: {
              _ContextMenuIntent: CallbackAction<_ContextMenuIntent>(
                onInvoke: (_) {
                  _openContextMenuAtCentre();
                  return null;
                },
              ),
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onActivate?.call();
                  return null;
                },
              ),
            },
            // Not the detector's onShowHoverHighlight: on iOS and Android it
            // stays silent until a key was pressed (UI-081).
            child: MouseRegion(
              onEnter: (_) => _setHover(widget.focusable),
              onExit: (_) => _setHover(false),
              onHover: (e) {
                if (still) return;
                final box = context.findRenderObject() as RenderBox?;
                if (box == null || !box.hasSize) return;
                setState(
                  () => _pointer = Offset(
                    e.localPosition.dx / box.size.width,
                    e.localPosition.dy / box.size.height,
                  ),
                );
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: d.isPhone
                    ? (_) => setState(() => _pressed = true)
                    : null,
                onTapUp: d.isPhone
                    ? (_) => setState(() => _pressed = false)
                    : null,
                onTapCancel: d.isPhone
                    ? () => setState(() => _pressed = false)
                    : null,
                onTap: widget.onActivate == null ? null : _tap,
                onLongPressStart: widget.onContextMenu == null
                    ? null
                    : (e) {
                        setState(() => _pressed = false);
                        Haptics.play(HapticEvent.longPress);
                        widget.onContextMenu!(e.globalPosition);
                      },
                onSecondaryTapUp: widget.onContextMenu == null
                    ? null
                    : (e) => widget.onContextMenu!(e.globalPosition),
                child: _withBelow(
                  AnimatedScale(
                    scale: scale,
                    duration: motion.duration(
                      lifted ? KMotion.focus : KMotion.focusOut,
                    ),
                    curve: lifted ? KMotion.focusCurve : Curves.easeOut,
                    child: AnimatedContainer(
                      duration: motion.duration(KMotion.focus),
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        boxShadow: [
                          if (showShadow) ...[
                            BoxShadow(
                              color: PaTokens.focusShadow.color,
                              blurRadius: PaTokens.focusShadow.blurRadius / 2,
                              offset: PaTokens.focusShadow.offset / 2,
                            ),
                            // The gap, over whatever is behind the card.
                            if (focused && widget.lift)
                              BoxShadow(
                                color: KColors.bgBase,
                                spreadRadius: ringGap + 1,
                              ),
                          ],
                        ],
                      ),
                      // Always a decoration (transparent without focus): adding
                      // and removing it changed the widget tree and re-created
                      // the focus nodes of buttons inside (UI-021: Shift+Tab
                      // got stuck next to a source row's Rescan and Remove).
                      foregroundDecoration: edge,
                      child: ClipRRect(
                        borderRadius: radius,
                        clipBehavior: widget.clip ? Clip.antiAlias : Clip.none,
                        // Always in the tree (opacity 1 most of the time), so
                        // the dim never re-creates focus nodes inside; at 1 it
                        // paints straight through (no layer), so phones and
                        // computers look exactly as before.
                        child: TvIdleDim(
                          key: const ValueKey('k-focusable-idle-dim'),
                          opacity: idle && !focused ? tvIdleDimOpacity : 1,
                          duration: motion.duration(
                            idle ? KMotion.focusOut * 3 : KMotion.focus,
                          ),
                          child: content,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether the focus is drawn (DSN-053): on a TV always; on a computer
/// from the first key that moves it until the next click, so a page opened
/// with the mouse has no ring on its first button.
class KFocusLook extends InheritedWidget {
  const KFocusLook({super.key, required this.shown, required super.child});

  final bool shown;

  /// True where nothing says otherwise.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KFocusLook>()?.shown ?? true;

  /// [of] without listening to it, for handlers.
  static bool shownIn(BuildContext context) =>
      context.getInheritedWidgetOfExactType<KFocusLook>()?.shown ?? true;

  /// Keys that move the focus: after one of them it has to be seen.
  static bool moves(LogicalKeyboardKey key) => _moving.contains(key);

  static final _moving = <LogicalKeyboardKey>{
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  @override
  bool updateShouldNotify(KFocusLook old) => old.shown != shown;
}

/// The keys that activate an element (the remote's OK, Enter, gamepad A).
final _activateKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
};

const _menuShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.contextMenu): _ContextMenuIntent(),
  SingleActivator(LogicalKeyboardKey.f10, shift: true): _ContextMenuIntent(),
  SingleActivator(LogicalKeyboardKey.gameButtonX): _ContextMenuIntent(),
  SingleActivator(LogicalKeyboardKey.gameButtonY): _ContextMenuIntent(),
};

// Once a press, however long it is held (BUG-257).
const _activateShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
      ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
      ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter, includeRepeats: false):
      ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.gameButtonA, includeRepeats: false):
      ActivateIntent(),
  ..._menuShortcuts,
};

/// Scrolls the element that takes keyboard focus into view (UI-021, WCAG
/// 2.4.11). Flutter's Tab traversal does this for a move inside a page, but
/// not when focus enters a page from the sidebar: the page's scope restores
/// a child that may be scrolled far away. Only for keyboard focus (not
/// touch) and not on TV, whose rows scroll focus themselves.
///
/// UI-060: Tab follows the reading order in lazily built lists too. Tab
/// only sees the elements that are built, so a list or row scrolled away
/// from its start used to be entered mid-way (a row of episodes at the
/// visible card, a long sub-page below its «Back» button). When Tab moves
/// focus into a scrolled list from outside it, the list jumps to its start
/// (Shift+Tab: to its end) and the move is made again, now with the first
/// (last) elements built.
class KeepFocusVisible extends StatefulWidget {
  const KeepFocusVisible({super.key, this.enabled = true, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<KeepFocusVisible> createState() => _KeepFocusVisibleState();
}

/// A page opened at a chosen place, not at its start (Settings, DSN-054):
/// Tab that comes into it goes on there and does not run back to its start.
class FocusEntersInPlace extends InheritedWidget {
  const FocusEntersInPlace({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FocusEntersInPlace>() != null;

  @override
  bool updateShouldNotify(FocusEntersInPlace old) => false;
}

/// A Tab (or Shift+Tab) move in progress: where it started.
class _TabMove {
  const _TabMove(this.from, {required this.forward, this.tries = 0});

  final FocusNode from;
  final bool forward;
  final int tries;
}

class _KeepFocusVisibleState extends State<KeepFocusVisible> {
  FocusNode? _last;
  _TabMove? _move;

  /// The last thing used was a key that moves the focus.
  bool _keys = false;

  final bool _keyboardFocus = KeyboardFocus._platform;

  @override
  void initState() {
    super.initState();
    if (_keyboardFocus) KeyboardFocus._attach();
    FocusManager.instance.addListener(_changed);
    HardwareKeyboard.instance.addHandler(_key);
    // A gamepad and the phone as a remote.
    keyPressWatchers.add(_key);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_changed);
    HardwareKeyboard.instance.removeHandler(_key);
    keyPressWatchers.remove(_key);
    if (_keyboardFocus) KeyboardFocus._detach();
    super.dispose();
  }

  bool _key(KeyEvent e) {
    if (e is KeyDownEvent && KFocusLook.moves(e.logicalKey)) _byKeys(true);
    return false;
  }

  void _byKeys(bool v) {
    if (v != _keys && mounted) setState(() => _keys = v);
  }

  /// Notes a Tab move before the traversal makes it (the focus change
  /// arrives later, in [_changed]).
  void _tabbed({required bool forward}) {
    final from = FocusManager.instance.primaryFocus;
    if (!widget.enabled || from == null) return;
    _move = _TabMove(from, forward: forward);
    _forgetMoveAfterFrame();
  }

  void _forgetMoveAfterFrame() {
    final move = _move;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_move, move)) _move = null;
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _changed() {
    final node = FocusManager.instance.primaryFocus;
    if (!widget.enabled || identical(node, _last)) return;
    _last = node;
    final move = _move;
    _move = null;
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
      return;
    }
    if (node == null || move != null && _toListStart(move, node)) return;
    _keepInView(node);
  }

  void _keepInView(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = node.context;
      if (!identical(FocusManager.instance.primaryFocus, node) ||
          ctx == null ||
          !ctx.mounted ||
          Scrollable.maybeOf(ctx) == null) {
        return;
      }
      // Scrolls only when the element is out of view, at either edge.
      for (final policy in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        unawaited(Scrollable.ensureVisible(ctx, alignmentPolicy: policy));
      }
      clearOfBar(node);
    });
  }

  /// When [move] took focus into lists it did not start in, scrolls the
  /// outermost of them that is not at its start in reading order
  /// (Shift+Tab: its end) there and, on the next frame, focuses its first
  /// (last) element. Returns whether it did. Rows inside are then entered
  /// the same way, one level at a time.
  bool _toListStart(_TabMove move, FocusNode node) {
    final ctx = node.context;
    final from = move.from.context;
    if (ctx == null || !ctx.mounted || from == null || !from.mounted) {
      return false;
    }
    if (move.tries >= 4) return false;
    ScrollableState? outer;
    for (
      var list = Scrollable.maybeOf(ctx);
      list != null && !_within(from, list);
      list = Scrollable.maybeOf(list.context)
    ) {
      final p = list.position;
      if (!p.hasContentDimensions || FocusEntersInPlace.of(list.context)) {
        continue;
      }
      final atMin = _readingStartIsMin(list) == move.forward;
      final target = atMin ? p.minScrollExtent : p.maxScrollExtent;
      if ((p.pixels - target).abs() >= .5) outer = list;
    }
    if (outer == null) return false;
    final p = outer.position;
    final atMin = _readingStartIsMin(outer) == move.forward;
    p.jumpTo(atMin ? p.minScrollExtent : p.maxScrollExtent);
    final list = outer;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !list.mounted) return;
      final edge = _edgeOf(list, first: move.forward);
      if (edge == null) return;
      final next = _TabMove(
        move.from,
        forward: move.forward,
        tries: move.tries + 1,
      );
      // It has the focus already (the last element of a page that Shift+Tab
      // entered): nothing would change and nobody would look where it is.
      if (edge.hasPrimaryFocus) {
        if (!_toListStart(next, edge)) _keepInView(edge);
        WidgetsBinding.instance.scheduleFrame();
        return;
      }
      _move = next;
      _forgetMoveAfterFrame();
      edge.requestFocus();
    });
    return true;
  }

  /// The first (or last) element of [list] in reading order among those in
  /// view: Tab's next stop when it enters the list from before (after) it.
  static FocusNode? _edgeOf(ScrollableState list, {required bool first}) {
    final box = list.context.findRenderObject();
    final scope = Focus.maybeOf(list.context, scopeOk: true)?.nearestScope;
    if (box is! RenderBox || !box.hasSize || scope == null) return null;
    final view = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    final nodes = [
      for (final n in scope.traversalDescendants)
        if (n is! FocusScopeNode &&
            (n.context?.mounted ?? false) &&
            _within(n.context!, list) &&
            !n.rect.isEmpty &&
            view.overlaps(n.rect))
          n,
    ];
    if (nodes.isEmpty) return null;
    final ltr =
        (Directionality.maybeOf(list.context) ?? TextDirection.ltr) ==
        TextDirection.ltr;
    // The top (bottom) line: everything level with the topmost (bottommost)
    // element; in it, the one at the start (end) of the line.
    final edge = nodes.reduce(
      (a, b) =>
          (first ? b.rect.top < a.rect.top : b.rect.bottom > a.rect.bottom)
          ? b
          : a,
    );
    final line = nodes.where(
      (n) =>
          first ? n.rect.top < edge.rect.bottom : n.rect.bottom > edge.rect.top,
    );
    final startLeft = first == ltr;
    return line.reduce(
      (a, b) =>
          (startLeft ? b.rect.left < a.rect.left : b.rect.right > a.rect.right)
          ? b
          : a,
    );
  }

  static bool _within(BuildContext context, ScrollableState list) {
    for (
      var s = Scrollable.maybeOf(context);
      s != null;
      s = Scrollable.maybeOf(s.context)
    ) {
      if (identical(s, list)) return true;
    }
    return false;
  }

  /// Whether the first element in reading order is at the list's minimum
  /// scroll offset (not so for reversed lists and right-to-left rows).
  static bool _readingStartIsMin(ScrollableState list) {
    final dir = list.position.axisDirection;
    if (axisDirectionToAxis(dir) == Axis.vertical) {
      return dir == AxisDirection.down;
    }
    final text = Directionality.maybeOf(list.context) ?? TextDirection.ltr;
    return dir == textDirectionToAxisDirection(text);
  }

  @override
  Widget build(BuildContext context) => Actions(
    actions: <Type, Action<Intent>>{
      NextFocusIntent: _TabAction<NextFocusIntent>(
        NextFocusAction(),
        () => _tabbed(forward: true),
      ),
      PreviousFocusIntent: _TabAction<PreviousFocusIntent>(
        PreviousFocusAction(),
        () => _tabbed(forward: false),
      ),
    },
    // The input device decides two looks more (DSN-053): whether the focus
    // is drawn, and where the light on the glass stands (at the mouse).
    child: PaLightScope(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _byKeys(false),
        child: KFocusLook(shown: !widget.enabled || _keys, child: widget.child),
      ),
    ),
  );
}

/// DSN-053: the navigation floats over the top of the page. What was scrolled
/// in just at the edge would stand under it (WCAG 2.4.11), so the page goes
/// a little further once [node] has the focus.
void clearOfBar(FocusNode node) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final ctx = node.context;
    if (ctx == null || !ctx.mounted || !node.hasPrimaryFocus) return;
    final page = Scrollable.maybeOf(ctx, axis: Axis.vertical);
    if (page == null || !page.position.hasContentDimensions) return;
    final view = _onCanvas(page.context, page);
    final own = _onCanvas(ctx, page);
    if (view == null || own == null) return;
    final bar = MediaQuery.paddingOf(page.context).top;
    // Only a list that runs under the bar.
    if (view.top >= bar) return;
    final under = bar + 8 - own.top;
    final p = page.position;
    if (under <= 0 || p.pixels <= p.minScrollExtent) return;
    p.jumpTo(math.max(p.minScrollExtent, p.pixels - under));
  });
  WidgetsBinding.instance.scheduleFrame();
}

/// Where [c] is in the navigator [page] is in, in its own points: the ones of
/// the scroll offsets, the paddings and the sizes of the density. On the
/// screen they are other ones: «TV mode» of a computer enlarges the canvas
/// (`TvModeScale`), and the strip of the demo stands above the navigator,
/// which the height of the bar does not count.
Rect? _onCanvas(BuildContext c, ScrollableState page) {
  final box = c.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return MatrixUtils.transformRect(
    box.getTransformTo(_canvasOf(page)),
    Offset.zero & box.size,
  );
}

RenderBox? _canvasOf(ScrollableState page) {
  final box = Navigator.maybeOf(page.context)?.context.findRenderObject();
  return box is RenderBox && box.hasSize ? box : null;
}

/// Marks what its page scrolls to by itself on a TV: [wholeOnTv] stays away,
/// or the two would pull the page to different places (DSN-053).
class PlacedByPage extends InheritedWidget {
  const PlacedByPage({super.key, required super.child});

  static bool holds(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PlacedByPage>() != null;

  @override
  bool updateShouldNotify(PlacedByPage old) => false;
}

/// What is read together with the focused element inside it: on a TV all of
/// [child] comes into the picture, as far as the element itself stays there.
/// Without it text under the last focus of a page is out of reach of a remote
/// (BUG-690).
class SeenTogether extends InheritedWidget {
  const SeenTogether({super.key, required super.child});

  static BuildContext? _around(BuildContext context) =>
      context.getElementForInheritedWidgetOfExactType<SeenTogether>();

  @override
  bool updateShouldNotify(SeenTogether old) => false;
}

/// A card at the end of what a row shows stands inside the margins of the
/// page, ring and all: a TV cuts the edges off (DSN-065).
void _insideRow(BuildContext ctx) {
  final d = KDensity.of(ctx);
  final row = Scrollable.maybeOf(ctx, axis: Axis.horizontal)?.position;
  final box = ctx.findRenderObject();
  if (!d.isTv ||
      row == null ||
      !row.hasContentDimensions ||
      box is! RenderBox ||
      !box.attached) {
    return;
  }
  final view = RenderAbstractViewport.maybeOf(box);
  if (view == null) return;
  // A row that is not as wide as the page has margins of its own.
  if (row.viewportDimension < MediaQuery.sizeOf(ctx).width - 1) return;
  final start = view.getOffsetToReveal(box, 0).offset - d.pageInsets.left;
  final end = view.getOffsetToReveal(box, 1).offset + d.pageInsets.right;
  // Wider than the page: its beginning.
  final to = (end > start ? start : row.pixels.clamp(end, start)).clamp(
    row.minScrollExtent,
    row.maxScrollExtent,
  );
  if ((to - row.pixels).abs() >= .5) row.jumpTo(to);
}

/// DSN-053: on a TV the focused element is the lamp of the screen, so all of
/// it is in the picture: its ring and, in a row of cards, the caption under
/// it, inside the area no TV cuts off. Going [up] the heading of a row comes
/// with it, and from the first line of a page the page goes back to its start,
/// so the banner stands whole again.
void wholeOnTv(FocusNode node, {bool up = false}) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final ctx = node.context;
    if (ctx == null || !ctx.mounted || !node.hasPrimaryFocus) return;
    _insideRow(ctx);
    if (PlacedByPage.holds(ctx)) return;
    final d = KDensity.of(ctx);
    final page = Scrollable.maybeOf(ctx, axis: Axis.vertical);
    if (!d.isTv || page == null || !page.position.hasContentDimensions) return;
    final view = _onCanvas(page.context, page);
    final focused = _onCanvas(ctx, page);
    if (view == null || focused == null) return;
    final row = Scrollable.maybeOf(ctx, axis: Axis.horizontal);
    // The row holds the cards with their captions.
    final own = focused.inflate(_ringReach);
    final rowRect = row == null ? null : _onCanvas(row.context, page);
    final around = SeenTogether._around(ctx);
    final block = around == null ? null : _onCanvas(around, page);
    final bottom = [
      own.bottom,
      ?rowRect?.bottom,
      ?block?.bottom,
    ].reduce(math.max);
    final p = page.position;
    final floor = math.min(
      view.bottom,
      (_canvasOf(page)?.size.height ?? MediaQuery.sizeOf(ctx).height) -
          d.pageInsets.bottom,
    );
    final ceiling = math.max(
      view.top,
      MediaQuery.paddingOf(page.context).top + 8,
    );
    var to = p.pixels;
    if (bottom > floor) {
      to += math.min(bottom - floor, math.max(0, own.top - ceiling));
    } else if (up) {
      if (_firstOnPage(node, page)) {
        to = p.minScrollExtent;
      } else if (row != null) {
        // The heading of the row clear of the bar, not only its cards.
        to -= math.max(0, ceiling + _rowHeading - own.top);
      }
    }
    to = to.clamp(p.minScrollExtent, p.maxScrollExtent);
    if ((to - p.pixels).abs() < .5) return;
    final motion = PaMotion.of(ctx);
    if (motion.reduceMotion) {
      p.jumpTo(to);
    } else {
      unawaited(
        p.animateTo(to, duration: KMotion.page, curve: motion.standard),
      );
    }
  });
  WidgetsBinding.instance.scheduleFrame();
}

/// How far the ring of a focused card reaches past it.
const _ringReach = 10.0;

/// Height of the heading over a row of cards on a TV.
const _rowHeading = 40.0;

/// Whether nothing on [page] above [node] takes the focus.
bool _firstOnPage(FocusNode node, ScrollableState page) {
  final top = node.rect.top;
  for (final n
      in node.nearestScope?.traversalDescendants ?? const <FocusNode>[]) {
    final ctx = n.context;
    if (identical(n, node) || ctx == null || !ctx.mounted) continue;
    if (n is FocusScopeNode || n.rect.isEmpty || n.rect.center.dy >= top) {
      continue;
    }
    if (identical(Scrollable.maybeOf(ctx, axis: Axis.vertical), page)) {
      return false;
    }
  }
  return true;
}

/// Flutter's own Tab action, after a note of the move (UI-060).
class _TabAction<T extends Intent> extends Action<T> {
  _TabAction(this.inner, this.before);

  final Action<T> inner;
  final VoidCallback before;

  @override
  bool invoke(T intent) {
    before();
    return inner.invoke(intent) as bool;
  }

  @override
  KeyEventResult toKeyEventResult(T intent, covariant Object? invokeResult) =>
      inner.toKeyEventResult(intent, invokeResult);
}

class _ContextMenuIntent extends Intent {
  const _ContextMenuIntent();
}

/// Capsule button: white fill + dark label when focused on TV (01 §4.5).
class KButton extends StatefulWidget {
  const KButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.onLongPress,
    this.primary = false,
    this.autofocus = false,
    this.focusNode,
    this.expand = false,
    this.lens = false,
    this.tall = false,
    this.progress,
    this.detail,
    this.busy = false,
    this.destructive = false,
  });

  /// Takes something away for good (DSN-054): its words are red.
  final bool destructive;

  /// The one main action of a page (DSN-053): the sign sits in a disc of
  /// black glass with the ring of dispersed light round it.
  final bool lens;

  /// As tall as the [lens] button it stands beside.
  final bool tall;

  /// How far the film was watched, 0..1: the ring runs that far.
  final double? progress;

  /// What a [lens] button started is on its way: its ring runs (DSN-054).
  final bool busy;

  /// A quiet second line («8 min left») under the label of a [lens] button.
  final String? detail;

  final String label;
  final IconData? icon;

  /// Null: the button is dimmed and does nothing.
  final VoidCallback? onPressed;

  /// Takes the width it is given, the label in the middle (DSN-038: the
  /// main button of a phone's detail page).
  final bool expand;

  /// Long press, right click, the menu key or holding OK on a remote
  /// (NET-013: more ways to play).
  final VoidCallback? onLongPress;
  final bool primary;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<KButton> createState() => _KButtonState();
}

class _KButtonState extends State<KButton> {
  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    return KFocusable(
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      onActivate: widget.onPressed,
      onContextMenu: widget.onLongPress == null
          ? null
          : (_) => widget.onLongPress!(),
      focusScale: d.focusScaleButton,
      radius: 999,
      light: false,
      ownNode: true,
      semanticLabel: widget.detail == null
          ? widget.label
          : '${widget.label}, ${widget.detail}',
      disabled: widget.onPressed == null && widget.onLongPress == null,
      builder: (context, active) {
        final focused = active;
        if (widget.lens) return _lensBody(context, d, theme, active);
        final disabled = widget.onPressed == null && widget.onLongPress == null;
        Color bg, fg;
        if (focused) {
          bg = KColors.focusFill;
          // Chosen, it is as red as it was: on the white plate a darker one.
          fg = widget.destructive ? KColors.focusProblem : KColors.focusLabel;
        } else if (widget.primary && !d.isTv) {
          // Like a [lens] button: on a TV white is only the focus.
          bg = KColors.accent;
          // DSN-030: the palette's label on the accent (dark on №12).
          fg = KColors.onAccent;
        } else {
          bg = KColors.onArt.withValues(alpha: .12);
          fg = widget.destructive ? KColors.statusProblem : KColors.onArt;
        }
        if (disabled) {
          // The remote's focus still shows where it stands.
          if (!focused) bg = bg.withValues(alpha: bg.a * .5);
          fg = fg.withValues(alpha: fg.a * .4);
        }
        final vPad = d.isTv ? 10.0 : 11.0;
        return AnimatedContainer(
          duration: KMotion.focus,
          constraints: BoxConstraints(
            minHeight: widget.tall ? _discOf(d) + 2 * _discInset : 0,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: d.isTv ? 22 : 20,
            vertical: vPad,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
          ),
          // The label is already the button's semantics label (UI-021:
          // TalkBack read "Play, Play").
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
              // Given more width than its words need, they stand in the middle.
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(widget.icon, color: fg, size: d.type.callout + 6),
                  const SizedBox(width: 8),
                ],
                // A long label on a phone (ru/uk) ends with «…» instead of
                // overflowing the pill (UI-056); large text goes on to a
                // second line first, as in a [lens] button.
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: MediaQuery.textScalerOf(context).scale(10) > 10.5
                        ? 2
                        : 1,
                    overflow: TextOverflow.ellipsis,
                    // Two lines stand in the middle too.
                    textAlign: widget.icon == null
                        ? TextAlign.center
                        : TextAlign.start,
                    style: theme.textTheme.labelLarge?.copyWith(color: fg),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

const _discInset = 5.0;
double _discOf(KDensity d) => d.isTv ? 36 : (d.isPhone ? 46 : 44);

/// How tall a [KButton.lens] and the [KButton.tall] beside it are.
double lensButtonHeight(KDensity d) => _discOf(d) + 2 * _discInset;

extension on _KButtonState {
  /// White capsule, black disc: the radii are concentric.
  Widget _lensBody(
    BuildContext context,
    KDensity d,
    ThemeData theme,
    bool active,
  ) {
    // On a TV only the focused button is lit; elsewhere it always is: the
    // one white thing on the page.
    // One with nothing to do is not white either; a busy one still is.
    final off =
        widget.onPressed == null && widget.onLongPress == null && !widget.busy;
    final lit = active || !d.isTv && !off;
    final bg = lit
        ? KColors.focusFill
        : KColors.onArt.withValues(alpha: off ? .08 : .16);
    final fg = (lit ? KColors.focusLabel : KColors.onArt).withValues(
      alpha: off ? .4 : 1,
    );
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final disc = _discOf(d);
    const inset = _discInset;
    // As wide as the page (a phone), the words stand in its middle, under
    // the title and over the row below; the ring stays at the start.
    final wide = widget.expand;
    // Large text goes on to a second line rather than lose its end.
    final lines = scale > 1.05 ? 2 : 1;
    final label = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Text(
          widget.label,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          textAlign: wide ? TextAlign.center : TextAlign.start,
          style: theme.textTheme.labelLarge?.copyWith(
            color: fg,
            fontSize: d.isTv ? null : 16,
            height: 1.2,
            letterSpacing: -.2,
          ),
        ),
        if (widget.detail case final detail?)
          Text(
            detail,
            maxLines: lines,
            overflow: TextOverflow.ellipsis,
            textAlign: wide ? TextAlign.center : TextAlign.start,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg.withValues(alpha: fg.a * .72),
              height: 1.25,
            ),
          ),
      ],
    );
    return AnimatedContainer(
      duration: KMotion.focus,
      constraints: BoxConstraints(minHeight: disc + 2 * inset),
      padding: EdgeInsets.fromLTRB(
        inset,
        inset,
        wide ? inset : (d.isTv ? 20 : 24),
        inset,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular((disc / 2 + inset) * scale),
      ),
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: disc,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: KColors.lens,
                ),
                child: PaMoonRing(
                  greet: true,
                  progress: widget.progress,
                  busy: widget.busy,
                  active: active,
                  inset: 3.4 * disc / 44,
                  scale: disc / 40,
                  child: Icon(
                    widget.icon,
                    color: KColors.onArt.withValues(alpha: off ? .4 : 1),
                    size: disc * .54,
                  ),
                ),
              ),
            ),
            SizedBox(width: d.isTv ? 11 : 13),
            if (wide)
              Expanded(
                child: _MiddleOfPill(before: disc + 13, child: label),
              )
            else
              Flexible(child: label),
          ],
        ),
      ),
    );
  }
}

/// The words of a wide main button: in the middle of the whole pill, whose
/// ring takes [before] of it at the start. Words that do not fit there move
/// towards the end and take all the room the ring leaves.
class _MiddleOfPill extends SingleChildRenderObjectWidget {
  const _MiddleOfPill({required this.before, super.child});

  final double before;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMiddleOfPill(before, Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, _RenderMiddleOfPill r) => r
    ..before = before
    ..direction = Directionality.of(context);
}

class _RenderMiddleOfPill extends RenderShiftedBox {
  _RenderMiddleOfPill(this._before, this._direction) : super(null);

  /// Kept free at the round end of the pill.
  static const _end = 12.0;

  double _before;
  set before(double v) {
    if (v == _before) return;
    _before = v;
    markNeedsLayout();
  }

  TextDirection _direction;
  set direction(TextDirection v) {
    if (v == _direction) return;
    _direction = v;
    markNeedsLayout();
  }

  BoxConstraints _inner(BoxConstraints c) =>
      BoxConstraints(maxWidth: math.max(0, c.maxWidth - _end));

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final s = child?.getDryLayout(_inner(constraints)) ?? Size.zero;
    return constraints.constrain(Size(constraints.maxWidth, s.height));
  }

  @override
  void performLayout() {
    final c = child;
    if (c == null) {
      size = constraints.smallest;
      return;
    }
    c.layout(_inner(constraints), parentUsesSize: true);
    size = constraints.constrain(Size(constraints.maxWidth, c.size.height));
    final room = math.max(0.0, size.width - _end - c.size.width);
    final x = ((size.width - _before - c.size.width) / 2).clamp(0.0, room);
    (c.parentData! as BoxParentData).offset = Offset(
      _direction == TextDirection.ltr ? x : size.width - x - c.size.width,
      (size.height - c.size.height) / 2,
    );
  }
}

/// Debounces focus-driven background changes (01 §4.7 crossfade-art).
class Debouncer {
  Debouncer(this.delay);
  final Duration delay;
  Timer? _t;
  void call(VoidCallback f) {
    _t?.cancel();
    _t = Timer(delay, f);
  }

  void cancel() => _t?.cancel();

  void dispose() => cancel();
}
