// SPDX-License-Identifier: MPL-2.0
//
// The context menu of a card (UI-063, the iOS «Photos» menu): a long press
// on the phone or tablet, a right click or a long touchpad press on a
// computer, a held OK or the menu key of a remote. The card lifts into a
// live preview, the rest of the screen blurs and darkens, and the entries
// sit under (phone) or beside (wide screens) the preview on a panel of
// liquid glass (DSN-024 PaGlass). Motion comes from the DSN-025 tokens
// (`motion.preview.in` / `motion.preview.out`), so Reduce Motion opens it
// at once; reduced transparency, a weak device or high contrast drop the
// blur (PaGlass falls back to its opaque colour, the backdrop only darkens).
//
// Haptics (UI-062): a firm tap when it opens, a light tick when a finger
// slides onto another entry, a tap on a pick and a warning on a destructive
// one. Closing: a tap beside the menu, a swipe down, «Back» or Escape.
//
// The menu is shared: library cards (screens/library_item_menu.dart) and
// Twitch stream cards (screens/twitch/twitch_browse.dart) use it; the same
// component is meant for episodes, music and other cards.
//
// DSN-038: without a preview it is the «•••» menu of a button (the detail
// pages): the glass panel alone, next to the button on a phone, tablet or
// computer (a popover), in the middle of the screen on a TV (a glass
// sheet); sections may carry a small grey title («Серии», «Медиатека»).

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'cards.dart' show KProgressBar;
import 'focusable.dart';
import 'k_overlays.dart';
import 'k_window.dart';

/// Blur of the screen behind the menu, px (palette-v2: ≈ 20).
const kLongPressMenuBlur = 20.0;

/// Darkening of the screen behind the menu (palette-v2: ≈ 30 %).
const kLongPressMenuDim = .30;

/// Darkening without blur (reduced transparency, a weak device): stronger,
/// so the menu still stands out.
const kLongPressMenuDimOpaque = .62;

/// On a TV the card itself stays lit and all the rest darkens, without a blur
/// (docs/design/tv-mode.md 10.12).
const kLongPressMenuDimTv = .60;

/// A downward swipe longer than this closes the menu, logical px.
const kLongPressMenuSwipeClose = 72.0;

/// One entry of [showLongPressMenu].
@immutable
class LongPressMenuAction<T> {
  const LongPressMenuAction({
    required this.value,
    required this.key,
    required this.icon,
    required this.label,
    this.enabled = true,
    this.note,
    this.destructive = false,
    this.selected,
    this.more = const [],
    this.ring = false,
    this.progress,
  });

  /// The second level (DSN-054): picking this entry shows these in its place,
  /// under a row that leads back. [showLongPressMenu] completes with the
  /// value of one of them, never with this one's.
  final List<LongPressMenuAction<T>> more;

  /// The main action of the menu: the ring of light round its sign, lit as
  /// far as [progress] (0..1).
  final bool ring;
  final double? progress;

  /// One of several to choose from (DSN-054): the chosen one has a tick,
  /// the others nothing, and the focus starts at it. Null: a plain action.
  final bool? selected;

  /// What [showLongPressMenu] completes with when this entry is picked.
  final T value;

  /// The key of the entry's widget (tests, the test catalog).
  final Key key;

  /// Null: its place stays empty (the values not chosen of a pick).
  final IconData? icon;
  final String label;

  /// False: shown greyed out with [note] («скоро»), not pickable.
  final bool enabled;

  /// A short mark after the label (a disabled entry's «скоро»).
  final String? note;

  /// Red, with its own haptic pattern; the caller confirms it and offers
  /// «Отменить» ([confirmDestructive], showUndoSnack).
  final bool destructive;
}

/// Opens the context menu of a card.
///
/// [preview] is the lifted card (see [LongPressMenuPreview]); [quick] are up
/// to four icon buttons on top of the panel (Watch, Favourite …); [sections]
/// are the groups of rows under them, separated by a thin gap, and
/// [sectionTitles] (by index, null for none) name them. [origin] is where
/// the gesture was (global): the preview grows out of it. Without a
/// [preview] the panel opens next to [anchor], the global box of the button
/// that opened it (DSN-038; in the middle on a TV). [label] names the menu for screen readers.
/// Completes with the picked entry's value, or null when the menu was
/// closed. [footer] is a quiet line under the entries of a choice.
Future<T?> showLongPressMenu<T>(
  BuildContext context, {
  Widget? preview,
  required String label,
  List<LongPressMenuAction<T>> quick = const [],
  List<List<LongPressMenuAction<T>>> sections = const [],
  List<String?> sectionTitles = const [],
  Offset? origin,
  Rect? anchor,
  VoidCallback? onPreviewTap,
  String? footer,
}) {
  final kept = [
    for (final (i, s) in sections.indexed)
      if (s.isNotEmpty) (s, i < sectionTitles.length ? sectionTitles[i] : null),
  ];
  final lit = preview == null ? null : _litCard(context, origin);
  final motion = PaMotion.of(context);
  // The answers of a row open with its tap and are felt when one is picked
  // (SettingsChoiceTile): no swell of a long press.
  final choice = sections.any((s) => s.any((a) => a.selected != null));
  // UI-062: a distinct tap when the menu opens (KFocusable plays it for the
  // long press already; the throttle drops the repeat).
  if (!choice) Haptics.play(HapticEvent.longPress);
  // UI-065: a soft swell when the menu opens (a long OK on TV).
  if (!choice) UiSounds.play(UiSound.longPress);
  return Navigator.of(context, rootNavigator: true).push<T>(
    _LongPressMenuRoute<T>(
      preview: preview,
      label: label,
      quick: quick,
      sections: [for (final (s, _) in kept) s],
      sectionTitles: [for (final (_, t) in kept) t],
      origin: switch (origin ?? anchor?.center) {
        final o? => onCanvas(context, o),
        null => null,
      },
      anchor: anchor,
      lit: lit,
      onPreviewTap: onPreviewTap,
      footer: footer,
      inDuration: motion.previewIn.duration,
      outDuration: motion.previewOut.duration,
      curve: motion.emphasized,
      dismissLabel: context.l10n.commonCardMenuClose,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: Navigator.of(context, rootNavigator: true).context,
      ),
    ),
  );
}

/// The card of a TV the remote holds, on the canvas: the menu grows out of its
/// side and it stays lit. Null: no TV, or the menu was opened elsewhere (a
/// mouse on another card).
Rect? _litCard(BuildContext context, Offset? origin) {
  if (origin == null || !KDensity.of(context).isTv) return null;
  final box = FocusManager.instance.primaryFocus?.context?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  // Also where the light of the focus drew it larger.
  final card = Rect.fromPoints(
    onCanvas(context, box.localToGlobal(Offset.zero)),
    onCanvas(context, box.localToGlobal(box.size.bottomRight(Offset.zero))),
  );
  return (card.center - onCanvas(context, origin)).distance < 4 ? card : null;
}

/// Asks before a destructive entry: «Удалить …?» with [confirmLabel] in red
/// and «Отмена». True when confirmed.
Future<bool> confirmDestructive(
  BuildContext context, {
  required String title,
  String? message,
  required String confirmLabel,
  Key confirmKey = const ValueKey('long-press-menu-confirm-ok'),
  Key cancelKey = const ValueKey('long-press-menu-confirm-cancel'),
  Widget Function(Widget window)? around,
}) async {
  final l = context.l10n;
  final ok = await showKDialog<bool>(
    context: context,
    builder: (context) {
      final window = KWindow(
        key: const ValueKey('long-press-menu-confirm'),
        title: title,
        message: message,
        actions: [
          KButton(
            key: cancelKey,
            // The remote starts at the way out.
            autofocus: KDensity.of(context).isTv,
            label: l.commonCancel,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          KButton(
            key: confirmKey,
            destructive: true,
            label: confirmLabel,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      );
      return around?.call(window) ?? window;
    },
  );
  return ok ?? false;
}

class _LongPressMenuRoute<T> extends PopupRoute<T> {
  _LongPressMenuRoute({
    required this.preview,
    required this.label,
    required this.quick,
    required this.sections,
    required this.sectionTitles,
    required this.origin,
    required this.anchor,
    required this.lit,
    required this.onPreviewTap,
    required this.footer,
    required this.inDuration,
    required this.outDuration,
    required this.curve,
    required this.dismissLabel,
    required this.capturedThemes,
  });

  final Widget? preview;
  final String label;
  final List<LongPressMenuAction<T>> quick;
  final List<List<LongPressMenuAction<T>>> sections;
  final List<String?> sectionTitles;
  final Offset? origin;
  final Rect? anchor;

  /// [_litCard]: the menu stands beside it.
  final Rect? lit;
  final VoidCallback? onPreviewTap;
  final String? footer;
  final Duration inDuration;
  final Duration outDuration;
  final Curve curve;
  final String dismissLabel;
  final CapturedThemes capturedThemes;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => dismissLabel;

  @override
  Duration get transitionDuration => inDuration;

  @override
  Duration get reverseTransitionDuration => outDuration;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: curve,
      reverseCurve: curve.flipped,
    );
    return capturedThemes.wrap(
      _LongPressMenuView<T>(
        animation: curved,
        preview: preview,
        label: label,
        quick: quick,
        sections: sections,
        sectionTitles: sectionTitles,
        origin: origin,
        anchor: anchor,
        lit: lit,
        onPreviewTap: onPreviewTap,
        footer: footer,
        dismissLabel: dismissLabel,
      ),
    );
  }
}

class _LongPressMenuView<T> extends StatefulWidget {
  const _LongPressMenuView({
    required this.animation,
    required this.preview,
    required this.label,
    required this.quick,
    required this.sections,
    required this.sectionTitles,
    required this.origin,
    required this.anchor,
    required this.lit,
    required this.onPreviewTap,
    required this.footer,
    required this.dismissLabel,
  });

  final Animation<double> animation;
  final Widget? preview;
  final String label;
  final List<LongPressMenuAction<T>> quick;
  final List<List<LongPressMenuAction<T>>> sections;
  final List<String?> sectionTitles;
  final Offset? origin;
  final Rect? anchor;

  /// [_litCard]: the menu stands beside it.
  final Rect? lit;
  final VoidCallback? onPreviewTap;
  final String? footer;
  final String dismissLabel;

  @override
  State<_LongPressMenuView<T>> createState() => _LongPressMenuViewState<T>();
}

class _LongPressMenuViewState<T> extends State<_LongPressMenuView<T>> {
  /// The entries' boxes, for sliding a finger across them.
  final _entryKeys = <LongPressMenuAction<T>, GlobalKey>{};

  /// The entry under a sliding finger.
  LongPressMenuAction<T>? _slide;
  Offset? _down;
  bool _dragged = false;
  double _pull = 0;
  bool _closing = false;

  final _scroll = ScrollController();

  /// The entry whose second level is shown.
  LongPressMenuAction<T>? _open;

  /// The one the way back came from: it takes the focus again.
  LongPressMenuAction<T>? _left;

  void _goBack() => setState(() {
    _left = _open;
    _open = null;
    _entryKeys.clear();
  });

  void _slideTo(Offset position) {
    final a = _entryAt(position);
    final target = a != null && a.enabled ? a : null;
    if (target == _slide) return;
    if (target != null) Haptics.play(HapticEvent.selection);
    setState(() => _slide = target);
  }

  /// A menu taller than the screen: there a moving finger scrolls it, it
  /// does not pick (BUG-243).
  bool get _scrolls =>
      _scroll.hasClients && _scroll.position.maxScrollExtent > 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  GlobalKey _keyOf(LongPressMenuAction<T> a) =>
      _entryKeys.putIfAbsent(a, GlobalKey.new);

  void _close() {
    if (_closing) return;
    _closing = true;
    Navigator.of(context).pop();
  }

  void _pick(LongPressMenuAction<T> a) {
    if (!a.enabled || _closing) return;
    if (a.more.isNotEmpty) {
      Haptics.play(HapticEvent.selection);
      setState(() {
        _open = a;
        _entryKeys.clear();
      });
      return;
    }
    _closing = true;
    // UI-062: a tap for a pick, the warning pattern for a removal.
    if (a.selected == null) {
      Haptics.play(a.destructive ? HapticEvent.warning : HapticEvent.tap);
    }
    Navigator.of(context).pop(a.value);
  }

  LongPressMenuAction<T>? _entryAt(Offset global) {
    for (final MapEntry(key: a, value: k) in _entryKeys.entries) {
      final box = k.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) continue;
      final local = box.globalToLocal(global);
      if ((Offset.zero & box.size).contains(local)) return a;
    }
    return null;
  }

  // A finger sliding over the panel highlights the entry under it with a
  // tick and picks it on release (iOS: press, slide, let go).
  void _onPointerDown(PointerDownEvent e) {
    _down = e.position;
    _dragged = false;
  }

  void _onPointerMove(PointerMoveEvent e) {
    final down = _down;
    if (down == null || _scrolls) return;
    if (!_dragged && (e.position - down).distance < kTouchSlop) return;
    _dragged = true;
    _slideTo(e.position);
  }

  void _onPointerUp(PointerUpEvent e) {
    final slide = _slide;
    final dragged = _dragged;
    _down = null;
    _dragged = false;
    if (slide != null) setState(() => _slide = null);
    if (dragged && slide != null) _pick(slide);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _down = null;
    _dragged = false;
    if (_slide != null) setState(() => _slide = null);
  }

  bool _onScroll(ScrollNotification n) {
    // A swipe down from the top closes the menu (also when it does not
    // scroll at all: the overscroll is what is counted).
    if (n is OverscrollNotification && n.dragDetails != null) {
      if (n.overscroll < 0) {
        _pull -= n.overscroll;
        if (_pull > kLongPressMenuSwipeClose) _close();
      }
    } else if (n is ScrollEndNotification) {
      _pull = 0;
    } else if (n is ScrollUpdateNotification &&
        n.dragDetails != null &&
        n.metrics.pixels > n.metrics.minScrollExtent) {
      _pull = 0;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final origin = widget.origin;
    // UI-080: on a half-open iPhone Duo the menu keeps to the side of the fold
    // it was called from.
    final side =
        PaFold.of(context)?.at(origin ?? Offset.zero) ??
        (Offset.zero & mq.size);
    final size = side.size;
    final d = KDensity.of(context);
    final opaque = PaGlassSettings.modeOf(context) == PaGlassMode.opaque;
    final wide = size.width >= 640 && size.width > size.height * .9;
    final a = widget.animation;
    final align = origin == null || size.isEmpty
        ? Alignment.center
        : Alignment(
            ((origin.dx - side.left) / size.width * 2 - 1).clamp(-1, 1),
            ((origin.dy - side.top) / size.height * 2 - 1).clamp(-1, 1),
          );
    final menuOnly = widget.preview == null;
    // DSN-038: the «•••» menu of a button opens next to it (a popover);
    // on a TV it is a glass sheet in the middle of the screen.
    final anchor = menuOnly && !d.isTv && !size.isEmpty ? widget.anchor : null;
    final previewWidth = wide
        ? (size.width * .42).clamp(260.0, d.isTv ? 640.0 : 480.0)
        : (size.width - 32).clamp(200.0, 440.0);
    final lit = widget.lit;
    final panelWidth = lit != null
        ? 240.0
        : menuOnly
        ? (d.isTv ? 460.0 : (size.width - 32).clamp(200.0, 320.0))
        : wide
        ? (size.width * .3).clamp(280.0, d.isTv ? 460.0 : 360.0)
        : previewWidth;

    final previewChild = widget.preview;
    // A square cover above the entries leaves them room (BUG-454).
    final square =
        previewChild is LongPressMenuPreview && previewChild.aspectRatio <= 1;
    final cardWidth = !wide && square
        ? math.min(previewWidth, math.max(160.0, size.height * .3))
        : previewWidth;
    final preview = previewChild == null
        ? null
        : ScaleTransition(
            scale: Tween<double>(begin: .86, end: 1).animate(a),
            alignment: align,
            child: FadeTransition(
              opacity: a,
              child: SizedBox(
                width: cardWidth,
                child: GestureDetector(
                  key: const ValueKey('long-press-menu-preview'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onPreviewTap == null
                      ? () {}
                      : () {
                          _closing = true;
                          Navigator.of(context).pop();
                          widget.onPreviewTap!();
                        },
                  child: previewChild,
                ),
              ),
            ),
          );
    final panelBox = SizedBox(
      width: panelWidth,
      child: Listener(
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: _Panel<T>(
          quick: _open == null ? widget.quick : const [],
          sections: _open == null ? widget.sections : [_open!.more],
          sectionTitles: _open == null ? widget.sectionTitles : const [],
          footer: _open == null ? widget.footer : null,
          rows: lit != null,
          slide: _slide,
          first: _open == null ? _left : null,
          backLabel: _open?.label,
          onBack: _goBack,
          keyOf: _keyOf,
          onPick: _pick,
        ),
      ),
    );
    final insets = EdgeInsets.fromLTRB(
      16 + math.max(mq.padding.left, side.left),
      16 + math.max(mq.padding.top, side.top),
      16 + math.max(mq.padding.right, mq.size.width - side.right),
      16 + math.max(mq.padding.bottom, mq.size.height - side.bottom),
    );
    if (anchor != null || lit != null) {
      final _MenuPlace layout = lit != null
          ? _BesideLayout(card: lit, insets: insets)
          : _AnchorLayout(anchor: anchor!, insets: insets);
      final popover = FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween<double>(begin: .9, end: 1).animate(a),
          alignment: layout.growFrom(mq.size),
          child: FocusTraversalGroup(
            child: FocusScope(
              autofocus: true,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: (mq.size.height - insets.vertical).clamp(
                    0.0,
                    double.infinity,
                  ),
                ),
                child: SingleChildScrollView(child: panelBox),
              ),
            ),
          ),
        ),
      );
      return _shell(
        context,
        opaque: opaque,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _barrier(const SizedBox.expand()),
            CustomSingleChildLayout(delegate: layout, child: popover),
          ],
        ),
      );
    }
    final panel = FadeTransition(
      opacity: a,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: Offset(wide ? -.04 : 0, wide ? 0 : -.04),
          end: Offset.zero,
        ).animate(a),
        child: panelBox,
      ),
    );
    final gap = SizedBox(width: d.gap * 1.5, height: d.isTv ? 18 : 14);
    final Widget content = preview == null
        ? panel
        : wide
        ? Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [preview, gap, panel],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [preview, gap, panel],
          );

    return _shell(
      context,
      opaque: opaque,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(
              parent: ClampingScrollPhysics(),
            ),
            child: _barrier(
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: box.maxWidth,
                  minHeight: box.maxHeight,
                ),
                child: Padding(
                  padding: insets,
                  child: Center(
                    child: FocusTraversalGroup(
                      child: FocusScope(autofocus: true, child: content),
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

  /// A tap beside the menu closes it (the barrier).
  Widget _barrier(Widget child) => Semantics(
    onTap: _close,
    label: widget.dismissLabel,
    child: GestureDetector(
      key: const ValueKey('long-press-menu-barrier'),
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: _close,
      child: child,
    ),
  );

  /// A choice that opened next to its row.
  bool get _choiceBeside =>
      widget.anchor != null &&
      !KDensity.of(context).isTv &&
      widget.sections.any((s) => s.any((a) => a.selected != null));

  /// Keys that close the menu, its semantics and the blurred, darkened
  /// screen behind [child].
  Widget _shell(
    BuildContext context, {
    required bool opaque,
    required Widget child,
  }) {
    final a = widget.animation;
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        SingleActivator(LogicalKeyboardKey.goBack): DismissIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonB): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              _open == null ? _close() : _goBack();
              return null;
            },
          ),
        },
        // «Back» of the system: a level up first.
        child: PopScope(
          canPop: _open == null,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && _open != null) _goBack();
          },
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: widget.label,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // The screen behind: blurred and darkened (palette-v2).
                AnimatedBuilder(
                  animation: a,
                  builder: (context, child) {
                    final t = a.value.clamp(0.0, 1.0);
                    if (widget.lit case final card?) {
                      return CustomPaint(
                        key: const ValueKey('long-press-menu-lit'),
                        painter: _LitCardPainter(
                          card: card,
                          colour: KColors.sunken.withValues(
                            alpha: kLongPressMenuDimTv * t,
                          ),
                        ),
                      );
                    }
                    final dim = ColoredBox(
                      color: KColors.sunken.withValues(
                        alpha:
                            (opaque
                                ? kLongPressMenuDimOpaque
                                : kLongPressMenuDim) *
                            t,
                      ),
                    );
                    // The answers of a row stay beside it: the page is not
                    // left, so it is not blurred away (DSN-054).
                    if (opaque || t == 0 || _choiceBeside) return dim;
                    final sigma = PaGlass.sigmaOf(kLongPressMenuBlur * t);
                    return BackdropFilter(
                      filter: ImageFilter.blur(
                        sigmaX: sigma,
                        sigmaY: sigma,
                        tileMode: TileMode.clamp,
                      ),
                      child: dim,
                    );
                  },
                ),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where a menu without a preview of its own stands, always inside [insets].
abstract class _MenuPlace extends SingleChildLayoutDelegate {
  const _MenuPlace({required this.insets});

  final EdgeInsets insets;

  /// The corner or the side it grows out of, for its scale transition.
  Alignment growFrom(Size size);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          (constraints.maxWidth - insets.horizontal).clamp(0, double.infinity),
          (constraints.maxHeight - insets.vertical).clamp(0, double.infinity),
        ),
      );
}

/// The menu of a card on a TV: beside [card], on the side with more room, its
/// middle at the middle of the card.
class _BesideLayout extends _MenuPlace {
  const _BesideLayout({required this.card, required super.insets});

  final Rect card;

  static const _gap = 16.0;

  bool _right(Size size) => size.width - card.right >= card.left;

  @override
  Alignment growFrom(Size size) =>
      _right(size) ? Alignment.centerLeft : Alignment.centerRight;

  @override
  Offset getPositionForChild(Size size, Size child) {
    final x = _right(size) ? card.right + _gap : card.left - _gap - child.width;
    final maxX = size.width - insets.right - child.width;
    final maxY = size.height - insets.bottom - child.height;
    return Offset(
      x.clamp(insets.left, math.max(insets.left, maxX)),
      (card.center.dy - child.height / 2).clamp(
        insets.top,
        math.max(insets.top, maxY),
      ),
    );
  }

  @override
  bool shouldRelayout(_BesideLayout old) =>
      old.card != card || old.insets != insets;
}

/// Darkens everything but [card].
class _LitCardPainter extends CustomPainter {
  const _LitCardPainter({required this.card, required this.colour});

  final Rect card;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      // With the line of the focus round it.
      ..addRRect(
        RRect.fromRectAndRadius(card.inflate(4), const Radius.circular(12)),
      ),
    Paint()..color = colour,
  );

  @override
  bool shouldRepaint(_LitCardPainter old) =>
      old.card != card || old.colour != colour;
}

/// Places the menu of a button (DSN-038) under [anchor], or above it when
/// there is no room below; its right edge under the button's right edge
/// when the button is in the right half of the screen, else its left edge
/// under the button's left edge; always inside [insets].
class _AnchorLayout extends _MenuPlace {
  const _AnchorLayout({required this.anchor, required super.insets});

  final Rect anchor;

  static const _gap = 8.0;

  bool _right(Size size) => anchor.center.dx > size.width / 2;

  @override
  Alignment growFrom(Size size) {
    final below = anchor.center.dy < size.height * .6;
    return switch ((below, _right(size))) {
      (true, true) => Alignment.topRight,
      (true, false) => Alignment.topLeft,
      (false, true) => Alignment.bottomRight,
      (false, false) => Alignment.bottomLeft,
    };
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    final roomBelow = size.height - insets.bottom - anchor.bottom - _gap;
    final roomAbove = anchor.top - _gap - insets.top;
    final below = child.height <= roomBelow || roomBelow >= roomAbove;
    final y = below ? anchor.bottom + _gap : anchor.top - _gap - child.height;
    final x = _right(size) ? anchor.right - child.width : anchor.left;
    final maxX = size.width - insets.right - child.width;
    final maxY = size.height - insets.bottom - child.height;
    return Offset(
      x.clamp(insets.left, maxX < insets.left ? insets.left : maxX),
      y.clamp(insets.top, maxY < insets.top ? insets.top : maxY),
    );
  }

  @override
  bool shouldRelayout(_AnchorLayout old) =>
      old.anchor != anchor || old.insets != insets;
}

/// The glass panel: the quick row, then the sections.
class _Panel<T> extends StatelessWidget {
  const _Panel({
    required this.quick,
    required this.sections,
    required this.sectionTitles,
    required this.footer,
    this.rows = false,
    required this.slide,
    required this.keyOf,
    required this.onPick,
    this.first,
    this.backLabel,
    required this.onBack,
  });

  /// Takes the first focus instead of the first entry.
  final LongPressMenuAction<T>? first;

  /// The second level is shown: the name of the entry it belongs to, on the
  /// row that leads back.
  final String? backLabel;
  final VoidCallback onBack;

  final List<LongPressMenuAction<T>> quick;
  final List<List<LongPressMenuAction<T>>> sections;
  final List<String?> sectionTitles;
  final String? footer;

  /// The narrow panel beside a card of a TV: the four signs are rows, too.
  final bool rows;
  final LongPressMenuAction<T>? slide;
  final GlobalKey Function(LongPressMenuAction<T>) keyOf;
  final ValueChanged<LongPressMenuAction<T>> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tv = KDensity.of(context).isTv;
    // The chosen one of a choice, else the first.
    final chosen =
        this.first ??
        [
          ...quick,
          ...sections.expand((s) => s),
        ].where((a) => a.selected ?? false).firstOrNull;
    var first = true;
    bool takeFirst([LongPressMenuAction<T>? a]) {
      if (chosen != null) return identical(a, chosen);
      final f = first;
      first = false;
      return f;
    }

    final back = backLabel;
    // Large text breaks the words under the four signs: then they are rows
    // like the others.
    final large = rows || MediaQuery.textScalerOf(context).scale(10) > 14;
    final children = <Widget>[
      if (back != null) ...[
        LongPressMenuEntry(
          key: const ValueKey('long-press-menu-back'),
          action: LongPressMenuAction<T?>(
            value: null,
            key: const ValueKey('long-press-menu-back'),
            icon: null,
            label: back,
          ),
          back: true,
          onPick: onBack,
        ),
        Divider(height: 9, thickness: 1, color: KColors.stroke),
      ],
      if (large)
        for (final a in quick)
          LongPressMenuEntry(
            key: a.key,
            boxKey: keyOf(a),
            action: a,
            autofocus: takeFirst(a) && a.enabled,
            highlighted: identical(slide, a),
            onPick: () => onPick(a),
          )
      else if (quick.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final a in quick)
                Expanded(
                  child: LongPressMenuEntry(
                    key: a.key,
                    boxKey: keyOf(a),
                    action: a,
                    quick: true,
                    autofocus: takeFirst() && a.enabled,
                    highlighted: identical(slide, a),
                    onPick: () => onPick(a),
                  ),
                ),
            ],
          ),
        ),
      for (final (i, section) in sections.indexed) ...[
        if (i > 0 || quick.isNotEmpty)
          Divider(height: 9, thickness: 1, color: KColors.stroke),
        // DSN-038: a small grey title over a section («Серии»).
        if (i < sectionTitles.length && sectionTitles[i] != null)
          Padding(
            padding: EdgeInsets.fromLTRB(20, tv ? 8 : 6, 20, tv ? 6 : 4),
            child: Text(
              sectionTitles[i]!,
              key: ValueKey('long-press-menu-section-$i'),
              // A reason (DSN-018) is a sentence.
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: KColors.textTertiary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        for (final a in section)
          LongPressMenuEntry(
            key: a.key,
            boxKey: keyOf(a),
            action: a,
            autofocus: takeFirst(a) && a.enabled,
            highlighted: identical(slide, a),
            onPick: () => onPick(a),
          ),
      ],
      if (footer case final words?)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
          child: Text(
            words,
            style: theme.textTheme.labelSmall?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        ),
    ];
    // DSN-030: the radius of the card preview popup, the same glass.
    return PaGlass(
      level: PaGlassLevel.regular,
      borderRadius: BorderRadius.circular(PaTokens.cardPreviewRadius),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        type: MaterialType.transparency,
        child: PaAnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          // A scope for each level: its own entry takes the focus.
          child: FocusScope(
            key: ValueKey(back),
            autofocus: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

/// One entry of the menu: a row, or an icon over a label in the quick row.
class LongPressMenuEntry extends StatelessWidget {
  const LongPressMenuEntry({
    super.key,
    required this.action,
    required this.onPick,
    this.boxKey,
    this.quick = false,
    this.autofocus = false,
    this.highlighted = false,
    this.back = false,
  });

  /// The row that leads back from the second level.
  final bool back;

  final LongPressMenuAction<Object?> action;
  final VoidCallback onPick;
  final GlobalKey? boxKey;
  final bool quick;
  final bool autofocus;

  /// Under a sliding finger.
  final bool highlighted;

  /// Whether the entry can be picked.
  bool get enabled => action.enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final a = action;
    final color = !a.enabled
        ? KColors.textTertiary
        : a.destructive
        ? KColors.statusProblem
        : KColors.textPrimary;
    final semantics = a.note == null ? a.label : '${a.label}, ${a.note}';
    return KeyedSubtree(
      key: boxKey,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: quick ? 2 : 8, vertical: 1),
        child: Semantics(
          enabled: a.enabled,
          selected: a.selected,
          inMutuallyExclusiveGroup: a.selected != null,
          child: KFocusable(
            autofocus: autofocus,
            light: false,
            // The white row is the focus; a line round it touched the edge
            // of the glass (DSN-053).
            frame: false,
            haptic: null,
            radius: 12,
            focusScale: 1,
            semanticLabel: semantics,
            selected: a.selected,
            onActivate: a.enabled ? onPick : null,
            builder: (context, focused) {
              // The quick row shows the focus on the sign alone: a white
              // disc, not a slab under four words (DSN-054).
              final fill = focused
                  ? (quick ? null : KColors.focusFill)
                  : highlighted
                  ? KColors.hover
                  : null;
              final fg = !focused
                  ? color
                  : a.destructive
                  ? KColors.focusProblem
                  : KColors.focusLabel;
              final sign = d.isTv ? 48.0 : 40.0;
              final glyph = quick
                  ? _Disc(
                      on: focused,
                      child: Icon(a.icon, size: d.isTv ? 28 : 23, color: fg),
                    )
                  : null;
              final row = quick
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: sign,
                            child: a.ring
                                ? PaMoonRing(
                                    progress: a.progress,
                                    active: highlighted || focused,
                                    inset: 2,
                                    child: Padding(
                                      padding: EdgeInsets.all(focused ? 5 : 0),
                                      child: glyph,
                                    ),
                                  )
                                : glyph,
                          ),
                          const SizedBox(height: 4),
                          _QuickLabel(a.label, color: color, strong: focused),
                        ],
                      ),
                    )
                  : Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: d.isTv ? 7 : 10,
                      ),
                      child: LayoutBuilder(
                        builder: (context, box) => Row(
                          children: [
                            if (back) ...[
                              Icon(
                                Icons.chevron_left_rounded,
                                size: 22,
                                color: fg,
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                a.label,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 2,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: fg,
                                ),
                              ),
                            ),
                            if (a.note case final note?) ...[
                              const SizedBox(width: 12),
                              // A long one («200 серий · 80 ч · …») leaves room
                              // for the name of the entry.
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: box.maxWidth * .6,
                                ),
                                child: Text(
                                  note,
                                  maxLines: 2,
                                  textAlign: TextAlign.end,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: focused
                                        ? KColors.focusLabel
                                        : KColors.textTertiary,
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 12),
                            if (a.selected ?? true)
                              Icon(
                                a.more.isEmpty
                                    ? a.icon
                                    : Icons.chevron_right_rounded,
                                size: 20,
                                color: fg,
                              )
                            else
                              const SizedBox.square(dimension: 20),
                          ],
                        ),
                      ),
                    );
              return ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: BorderRadius.circular(
                      KDensity.of(context).controlRadius,
                    ),
                  ),
                  child: row,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The round place of a sign in the quick row: white under the focus.
class _Disc extends StatelessWidget {
  const _Disc({required this.on, required this.child});

  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: on ? KColors.focusFill : null,
    ),
    child: Center(child: child),
  );
}

/// The words under a sign of the quick row: two lines at most, and a long
/// word is a little smaller rather than broken («Продовжити» on a phone 360
/// points wide).
class _QuickLabel extends StatelessWidget {
  const _QuickLabel(this.text, {required this.color, this.strong = false});

  /// The entry has the focus.
  final bool strong;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall!
        .copyWith(color: color, fontWeight: strong ? FontWeight.w700 : null);
    var longest = 0.0;
    for (final word in text.split(' ')) {
      final p = TextPainter(
        text: TextSpan(text: word, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      longest = math.max(longest, p.width.ceilToDouble() + 1);
      p.dispose();
    }
    return LayoutBuilder(
      builder: (context, box) => Text(
        text,
        maxLines: 2,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: longest <= box.maxWidth
            ? style
            : style.copyWith(
                fontSize:
                    style.fontSize! * math.max(.72, box.maxWidth / longest),
                letterSpacing: 0,
              ),
      ),
    );
  }
}

/// The lifted card of a [showLongPressMenu]: the art (a poster, a still or
/// a live frame) at [aspectRatio] with [overlays], then the title, a line
/// under it, an optional [progress] bar and an optional [action] line
/// («Продолжить S2 · E5»).
class LongPressMenuPreview extends StatelessWidget {
  const LongPressMenuPreview({
    super.key,
    required this.art,
    required this.title,
    this.subtitle,
    this.aspectRatio = 16 / 9,
    this.overlays = const [],
    this.progress,
    this.action,
    this.footer,
  });

  final Widget art;
  final String title;
  final String? subtitle;
  final double aspectRatio;
  final List<Widget> overlays;

  /// Watched share, 0..1.
  final double? progress;

  /// A line in the accent colour under the subtitle.
  final String? action;

  /// Anything else under the text (a live viewer count).
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(PaTokens.cardPreviewRadius);
    return PaGlass(
      level: PaGlassLevel.thick,
      borderRadius: radius,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.vertical(top: radius.topLeft),
            child: AspectRatio(
              aspectRatio: aspectRatio,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  art,
                  ...overlays,
                  if (progress case final p?)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 10,
                      child: KProgressBar(value: p),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: KColors.textPrimary,
                  ),
                ),
                if (subtitle case final s? when s.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      s,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                  ),
                if (action case final s?)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      s,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: KColors.accentSoft,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ?footer,
              ],
            ),
          ),
        ],
      ),
    );
  }
}
