// SPDX-License-Identifier: MPL-2.0
//
// The card of an in-app notice (UI-026, ADR-0090) over the whole app: in
// the corner under the bar on a TV, a computer and a tablet, across the top
// of a phone in the hand. It is
// a capsule first (DSN-054): a picture or a sign, one line, one action; a
// tap, the pointer or the focus opens it into the whole card. It never
// takes focus by itself. Up from the top edge of a screen (or F6) moves the
// remote's focus onto its buttons, Down or Back returns it where it was;
// Back on the card closes it. It hides by itself after a few seconds, but
// not while it has the focus or the pointer. Reduce Motion drops the slide;
// screen readers hear it through a live region (Android) or an
// announcement (elsewhere), and get more time.
//
// What stays until it is answered (an update, «What is new») is
// [InAppNoticeHost.standing]: the same corner, under the notice, reached the
// same way. On a TV both step aside while they would lie on the element in
// focus.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../l10n/l10n.dart';
import '../profiles/profile_controller.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/parts/tv_parts.dart' show tvPx;
import '../widgets/artwork.dart';
import '../widgets/focusable.dart' show KFocusLook;
import '../widgets/notice_capsule.dart';
import '../widgets/popup_route_watch.dart';
import 'in_app_notices.dart';
import 'new_media_banner.dart';
import 'notice_room.dart';
import 'tv_message.dart';

/// Wraps the app (inside `MaterialApp.builder`) and shows [notices] over
/// [child].
class InAppNoticeHost extends StatefulWidget {
  const InAppNoticeHost({
    super.key,
    required this.notices,
    required this.navigatorKey,
    required this.child,
    this.held,
    this.popups,
    this.profiles,
    this.top,
    this.standing,
    this.page,
  });

  /// The section on the screen, if its pages are what the user sees: a title
  /// opens in it, with the bars of the app around it (BUG-452).
  final BuildContext? Function()? page;

  /// A capsule that stays: the update of the app. It hides itself.
  final Widget? standing;

  final InAppNotices notices;

  /// How far the app's own bar reaches down from the status bar: the card
  /// in the corner starts under it (DSN-053).
  final ValueListenable<double>? top;

  /// While true no card shows and none hides by itself: they wait for it
  /// to turn false (a video player is open, BUG-016).
  final ValueListenable<bool>? held;

  /// Open dialogs, sheets and menus: a card would lie on their buttons, so
  /// it waits for them to close (BUG-177). «Typing from phone» does not: the
  /// field it is about is often in a dialog.
  final ValueListenable<int>? popups;

  /// Nobody who may see the library is there under the App Lock pad or «Who
  /// is watching?», and the "just watch" mode has none of the pages: a card
  /// names a title and opens it past the PIN, so it waits (BUG-443).
  final ProfileController? profiles;

  /// The app's navigator: button actions run in its context.
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  /// With a screen reader on, cards stay this many times longer.
  static const accessibleFactor = 3;

  @override
  State<InAppNoticeHost> createState() => _InAppNoticeHostState();
}

class _InAppNoticeHostState extends State<InAppNoticeHost> {
  Timer? _timer;
  InAppNotice? _timed;
  int _serial = -1;
  GlobalKey<_NoticeCardState> _cardKey = GlobalKey();
  bool _hovered = false;

  /// Focus on the card's buttons.
  bool _focused = false;

  /// Where the focus was before it moved onto the card.
  FocusNode? _returnTo;

  /// The focus of the capsule that stays.
  final _standing = FocusScopeNode(debugLabel: 'standing notice');

  /// Something moved on the page: look again what lies on what.
  final _moved = ValueNotifier<int>(0);

  InAppNotices get _notices => widget.notices;

  bool get _nobody {
    final p = widget.profiles;
    return p != null && (p.locked || p.pickerPending || p.justWatchActive);
  }

  bool get _held =>
      _nobody ||
      (widget.held?.value ?? false) ||
      ((widget.popups?.value ?? 0) > 0 && !_typingFromPhone);

  bool get _typingFromPhone => [
    ?_notices.current,
    ..._notices.queued,
  ].any((n) => n.kind == InAppNoticeKind.remoteInput);

  /// The current notice was announced (not while [_held]).
  int _announced = -1;

  @override
  void initState() {
    super.initState();
    _notices.addListener(_onChange);
    widget.held?.addListener(_onChange);
    widget.popups?.addListener(_onChange);
    widget.profiles?.addListener(_onChange);
    widget.top?.addListener(_onTop);
    NoticeRoom.bottom.addListener(_onRoom);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onChange());
  }

  @override
  void didUpdateWidget(InAppNoticeHost old) {
    super.didUpdateWidget(old);
    if (old.top != widget.top) {
      old.top?.removeListener(_onTop);
      widget.top?.addListener(_onTop);
    }
    if (old.notices != widget.notices ||
        old.held != widget.held ||
        old.popups != widget.popups ||
        old.profiles != widget.profiles) {
      old.notices.removeListener(_onChange);
      old.held?.removeListener(_onChange);
      old.popups?.removeListener(_onChange);
      old.profiles?.removeListener(_onChange);
      widget.notices.addListener(_onChange);
      widget.held?.addListener(_onChange);
      widget.popups?.addListener(_onChange);
      widget.profiles?.addListener(_onChange);
      _onChange();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _notices.removeListener(_onChange);
    widget.held?.removeListener(_onChange);
    widget.popups?.removeListener(_onChange);
    widget.profiles?.removeListener(_onChange);
    widget.top?.removeListener(_onTop);
    NoticeRoom.bottom.removeListener(_onRoom);
    _standing.dispose();
    _moved.dispose();
    super.dispose();
  }

  void _onTop() {
    if (mounted) setState(() {});
  }

  void _onRoom() {
    if (mounted) setState(() {});
  }

  void _onChange() {
    if (!mounted) return;
    final n = _notices.current;
    if (_notices.serial != _serial) {
      _serial = _notices.serial;
      // The card the focus was on is going away: back to the page.
      if (_focused) _restoreFocus();
      _hovered = false;
      _cardKey = GlobalKey();
    }
    // A held card is announced when it shows.
    if (n != null && !_held && _announced != _serial) {
      _announced = _serial;
      _announce(n);
    }
    _restartTimer();
    setState(() {});
  }

  Duration _durationOf(InAppNotice n) {
    final reader = MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    return reader ? n.duration * InAppNoticeHost.accessibleFactor : n.duration;
  }

  /// Runs the hide timer for the current notice unless it is held (focus,
  /// pointer); a new text of the same notice starts it again.
  void _restartTimer() {
    final n = _held ? null : _notices.current;
    final held = _focused || _hovered;
    if (n == null || held) {
      _timer?.cancel();
      _timer = null;
      _timed = held ? n : null;
      return;
    }
    if (identical(n, _timed) && _timer != null) return;
    _timer?.cancel();
    _timed = n;
    _timer = Timer(_durationOf(n), () {
      _timer = null;
      if (identical(_notices.current, n)) _notices.expire();
    });
  }

  void _announce(InAppNotice n) {
    // Android reads the card's live region; elsewhere it is announced.
    if (defaultTargetPlatform == TargetPlatform.android) return;
    final l = lookupL10n(context);
    if (l == null) return;
    final text = [n.title(l), if (n.body case final b?) b(l)].join('. ');
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        text,
        Directionality.maybeOf(context) ?? TextDirection.ltr,
      ),
    );
  }

  // ---------------------------------------------------------------- focus

  /// On a TV a message is only read: what it offers is in «Уведомления» of
  /// the quick menu (docs/design/tv-mode.md 10.12).
  bool get _hasCard => switch (_notices.current) {
    final n? => !_held && !_onlyRead(n),
    null => false,
  };

  /// The phone that types in a field here keeps its card and its «Отмена».
  bool _onlyRead(InAppNotice n) =>
      KDensity.of(context).isTv && n.kind != InAppNoticeKind.remoteInput;

  /// The first thing to press on the capsule that stays, if one is shown.
  FocusNode? get _standingFirst => _standing.context == null
      ? null
      : _standing.traversalDescendants
            .where((n) => n.canRequestFocus && !n.skipTraversal)
            .firstOrNull;

  void _enterCard() {
    final now = FocusManager.instance.primaryFocus;
    final card = _hasCard ? _cardKey.currentState : null;
    if (card == null) {
      final first = _standingFirst;
      if (first == null) return;
      _returnTo = now;
      first.requestFocus();
      return;
    }
    if (now != null && !card.contains(now)) _returnTo = now;
    card.focusFirst();
  }

  KeyEventResult _onStandingKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    final back =
        k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.browserBack ||
        k == LogicalKeyboardKey.gameButtonB;
    if (!back &&
        k != LogicalKeyboardKey.arrowDown &&
        k != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final moved =
        !back &&
        (FocusManager.instance.primaryFocus?.focusInDirection(
              k == LogicalKeyboardKey.arrowDown
                  ? TraversalDirection.down
                  : TraversalDirection.up,
            ) ??
            false);
    if (moved || e is KeyRepeatEvent) return KeyEventResult.handled;
    // Up: to the card over it, if there is one.
    if (k == LogicalKeyboardKey.arrowUp) {
      _cardKey.currentState?.focusFirst();
    } else {
      _restoreFocus();
    }
    return KeyEventResult.handled;
  }

  void _restoreFocus() {
    final back = _returnTo;
    _returnTo = null;
    _focused = false;
    if (back != null && back.context != null && back.canRequestFocus) {
      back.requestFocus();
    } else {
      // The screen it was on has closed: the page under the card.
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  void _onCardFocus(bool focused) {
    if (_focused == focused) return;
    _focused = focused;
    _restartTimer();
  }

  void _onHover(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    _restartTimer();
  }

  /// Who touches the card reads it: its time starts again, it does not go
  /// away under the finger (BUG-480).
  void _onTouch(PointerDownEvent _) {
    _timed = null;
    _restartTimer();
  }

  /// Keys of the page under the card: Up at the top edge (and F6) move the
  /// focus onto the card.
  KeyEventResult _onPageKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || _focused || _standing.hasFocus) {
      return KeyEventResult.ignored;
    }
    if (!_hasCard && _standingFirst == null) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.f6) {
      _enterCard();
      return KeyEventResult.handled;
    }
    if (e.logicalKey != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final before = FocusManager.instance.primaryFocus;
    final ctx = before?.context;
    if (before == null || ctx == null) return KeyEventResult.ignored;
    // Text fields keep their arrow keys.
    if (ctx.widget is EditableText ||
        ctx.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    Actions.maybeInvoke(
      ctx,
      const DirectionalFocusIntent(TraversalDirection.up),
    );
    // The focus moves at the end of this task: only then it is known whether
    // the page had anywhere to go.
    scheduleMicrotask(() {
      if (mounted && identical(FocusManager.instance.primaryFocus, before)) {
        _enterCard();
      }
    });
    return KeyEventResult.handled;
  }

  // -------------------------------------------------------------- actions

  void _dismiss() {
    if (_focused) _restoreFocus();
    _notices.dismiss();
  }

  void _activate([NoticeAction? action]) {
    if (_focused) _restoreFocus();
    final ctx =
        widget.page?.call() ?? widget.navigatorKey.currentContext ?? context;
    unawaited(_notices.activate(ctx, action: action));
  }

  @override
  Widget build(BuildContext context) {
    final n = _held ? null : _notices.current;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final width = MediaQuery.sizeOf(context).width;
    // A tablet has the bar of a computer over its pages: the corner under it.
    final compact = KDensity.of(context).isCompact(context);
    final tv = KDensity.of(context).isTv;
    final serial = _serial;
    // BUG-355: over «Файлы» the card stands at the bottom.
    final bottom = tv ? null : NoticeRoom.bottom.value;
    final low = bottom != null;
    final switcher = AnimatedSwitcher(
      duration: reduce ? Duration.zero : KMotion.focus * 2,
      reverseDuration: reduce ? Duration.zero : KMotion.focus,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (current, previous) => Stack(
        alignment: compact ? Alignment.topCenter : Alignment.topRight,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) {
        final leaving = child.key != ValueKey(serial);
        final slide = Tween<Offset>(
          begin: compact ? Offset(0, low ? .6 : -.6) : const Offset(.25, 0),
          end: Offset.zero,
        ).animate(animation);
        Widget out = FadeTransition(
          opacity: animation,
          child: SlideTransition(position: slide, child: child),
        );
        if (leaving) {
          out = IgnorePointer(
            child: ExcludeFocus(child: ExcludeSemantics(child: out)),
          );
        }
        return out;
      },
      child: n == null
          ? const SizedBox.shrink(key: ValueKey(-1))
          : KeyedSubtree(
              key: ValueKey(serial),
              child: _onlyRead(n)
                  ? TvMessage(notice: n)
                  : FloatingCard(
                      child: _NoticeCard(
                        key: _cardKey,
                        notice: n,
                        more: _notices.queued.length,
                        compact: compact,
                        tv: tv,
                        onActivate: _activate,
                        onDismiss: _dismiss,
                        onFocusChange: _onCardFocus,
                        onHover: _onHover,
                        onLeave: _restoreFocus,
                      ),
                    ),
            ),
    );
    // The card, and under it what stays.
    // BUG-355: a page that keeps room for the card does it for both.
    final corner = NoticeCardHeight(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: compact
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.end,
        children: [
          Listener(onPointerDown: _onTouch, child: switcher),
          if (widget.standing case final standing?)
            FocusScope(
              node: _standing,
              onKeyEvent: _onStandingKey,
              child: Padding(
                padding: EdgeInsets.only(top: n == null ? 0 : 10),
                child: standing,
              ),
            ),
        ],
      ),
    );
    final Widget placed = compact
        ? Positioned(
            top: low ? null : 0,
            bottom: low ? bottom - 8 : null,
            left: 0,
            right: 0,
            child: SafeArea(
              top: !low,
              bottom: false,
              minimum: const EdgeInsets.all(8),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: corner,
                ),
              ),
            ),
          )
        : Positioned(
            // Under the bar: the menu stays free. A page without the bar has
            // its own buttons there.
            top: low
                ? null
                : tv
                ? tvPx(156)
                : math.max(78, (widget.top?.value ?? 0) + 16),
            bottom: bottom,
            // On the edge of the page, as the end of the bar.
            right: KDensity.of(context).pageInsets.right,
            child: SafeArea(
              // UI-080: the sides are in pageInsets.
              left: false,
              right: false,
              top: !low,
              bottom: false,
              child: _BesideFocus(
                enabled: tv,
                moved: _moved,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: (tv ? 640.0 : 520.0).clamp(0, width - 40),
                  ),
                  child: corner,
                ),
              ),
            ),
          );
    final page = tv
        ? NotificationListener<ScrollNotification>(
            onNotification: (_) {
              _moved.value++;
              return false;
            },
            child: widget.child,
          )
        : widget.child;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onPageKey,
      child: Stack(
        children: [
          Positioned.fill(child: page),
          placed,
        ],
      ),
    );
  }
}

/// On a TV the capsule never lies on the element in focus: it goes past the
/// edge of the screen until the focus is elsewhere. It moves whole, a fading
/// lens would be black.
class _BesideFocus extends StatefulWidget {
  const _BesideFocus({
    required this.enabled,
    required this.moved,
    required this.child,
  });

  final bool enabled;
  final Listenable moved;
  final Widget child;

  @override
  State<_BesideFocus> createState() => _BesideFocusState();
}

class _BesideFocusState extends State<_BesideFocus> {
  final _place = GlobalKey();
  bool _aside = false;
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_ask);
    widget.moved.addListener(_ask);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_ask);
    widget.moved.removeListener(_ask);
    super.dispose();
  }

  void _ask() {
    if (_asked || !widget.enabled) return;
    _asked = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _asked = false;
        if (mounted) _look();
      })
      ..scheduleFrame();
  }

  void _look() {
    // Where it stands when it does not step aside.
    final box = _place.currentContext?.findRenderObject();
    final focus = FocusManager.instance.primaryFocus;
    if (box is! RenderBox || !box.hasSize || focus == null) return;
    final at = focus.context?.findRenderObject();
    final own = focus.ancestors.any(
      (n) => n.context != null && _isIn(n.context!),
    );
    var aside = false;
    if (!own &&
        focus is! FocusScopeNode &&
        !box.size.isEmpty &&
        at is RenderBox &&
        at.attached &&
        at.hasSize) {
      final mine = box.localToGlobal(Offset.zero) & box.size;
      final its = MatrixUtils.transformRect(
        at.getTransformTo(null),
        Offset.zero & at.size,
      );
      aside = its.inflate(6).overlaps(mine);
    }
    if (aside != _aside) setState(() => _aside = aside);
  }

  bool _isIn(BuildContext context) =>
      context.findAncestorStateOfType<_BesideFocusState>() == this;

  @override
  Widget build(BuildContext context) => widget.enabled
      ? SizedBox(
          key: _place,
          child: IgnorePointer(
            ignoring: _aside,
            child: AnimatedSlide(
              // Its own width and the margin of the page.
              offset: Offset(_aside ? 1.2 : 0, 0),
              duration: PaMotion.of(context).normal,
              curve: _aside ? Curves.easeInCubic : Curves.easeOutCubic,
              child: widget.child,
            ),
          ),
        )
      : widget.child;
}

/// The l10n of [context], if the app's localizations are loaded.
AppLocalizations? lookupL10n(BuildContext context) =>
    Localizations.of<AppLocalizations>(context, AppLocalizations);

class _NoticeCard extends StatefulWidget {
  const _NoticeCard({
    super.key,
    required this.notice,
    required this.more,
    required this.compact,
    required this.tv,
    required this.onActivate,
    required this.onDismiss,
    required this.onFocusChange,
    required this.onHover,
    required this.onLeave,
  });

  final InAppNotice notice;

  /// Notices waiting after this one.
  final int more;
  final bool compact;
  final bool tv;

  /// The primary button: the notice's action, or the open action of the
  /// page of a media banner.
  final ValueChanged<NoticeAction?> onActivate;
  final VoidCallback onDismiss;
  final ValueChanged<bool> onFocusChange;
  final ValueChanged<bool> onHover;

  /// Down on the card: the focus goes back to the page.
  final VoidCallback onLeave;

  @override
  State<_NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<_NoticeCard> {
  final _scope = FocusScopeNode(debugLabel: 'in-app notice');
  final _action = FocusNode(debugLabel: 'notice action');
  final _close = FocusNode(debugLabel: 'notice dismiss');
  final _page = FocusNode(debugLabel: 'notice media');

  /// The remote is on the picture of the banner: the whole card is lit.
  bool _pageIn = false;
  double _drag = 0;

  /// The title of the media banner page shown (DSN-032), by identity: a
  /// batch posted again (with ratings, or re-sorted with more titles)
  /// keeps it.
  String? _shownId;

  /// The focus or the pointer is anywhere on the card (its buttons
  /// included): the banner's pages stay put.
  bool _focusIn = false;
  bool _hoverIn = false;

  int get _mediaIndex {
    final media = widget.notice.media;
    final at = media.indexWhere((m) => m.item.id == _shownId);
    return at < 0 ? 0 : at;
  }

  bool contains(FocusNode node) =>
      node == _scope || node.ancestors.contains(_scope);

  NoticeMedia? get _media {
    final media = widget.notice.media;
    if (media.isEmpty) return null;
    return media[_mediaIndex];
  }

  /// What the primary button opens: the title shown for a media banner
  /// (no button for a page that cannot be opened, like its tap), else the
  /// notice's action.
  NoticeAction? get _openAction =>
      widget.notice.media.isEmpty ? widget.notice.onAction : _media?.onOpen;

  void _onHover(bool v) {
    widget.onHover(v);
    if (_hoverIn != v) setState(() => _hoverIn = v);
  }

  void _onFocus(bool v) {
    widget.onFocusChange(v);
    if (_focusIn == v) return;
    setState(() {
      _focusIn = v;
      // The remote went back to the page: a capsule again.
      if (!v) _touched = false;
    });
  }

  /// The capsule opens first: what the focus goes to is in the whole card.
  void focusFirst() {
    if (_media == null) {
      (_openAction != null ? _action : _close).requestFocus();
      return;
    }
    if (_page.context != null) return _page.requestFocus();
    setState(() => _touched = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _page.context != null) _page.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    _action.dispose();
    _close.dispose();
    _page.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.browserBack ||
        k == LogicalKeyboardKey.gameButtonB) {
      if (e is KeyDownEvent) widget.onDismiss();
      return KeyEventResult.handled;
    }
    // Up and Down move inside the card (the page of a banner above its
    // buttons); Down from the bottom row returns to the page, nothing is
    // above the card.
    if (k == LogicalKeyboardKey.arrowDown) {
      final moved =
          FocusManager.instance.primaryFocus?.focusInDirection(
            TraversalDirection.down,
          ) ??
          false;
      if (!moved && e is KeyDownEvent) widget.onLeave();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      FocusManager.instance.primaryFocus?.focusInDirection(
        TraversalDirection.up,
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Opened by a tap on a touch screen.
  bool _touched = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final n = widget.notice;
    final title = n.title(l);
    final body = n.body?.call(l);
    final media = n.media;
    final film = _media;
    // A screen reader gets all of it at once.
    final open =
        _touched ||
        _focusIn ||
        _hoverIn ||
        (MediaQuery.maybeAccessibleNavigationOf(context) ?? false);
    final openAction = _openAction;
    final action = openAction == null
        ? null
        : NoticeButton(
            key: const ValueKey('notice-action'),
            focusNode: _action,
            main: true,
            label: n.actionLabel?.call(l) ?? l.noticeOpen,
            name: n.actionLabel?.call(l) ?? l.noticeOpen,
            onPressed: () => widget.onActivate(openAction),
          );
    final dismissWords = n.dismissLabel?.call(l);
    // Opened under a finger, or a banner: the way out in words.
    final spelled = open && (widget.compact || film != null);
    final dismiss = NoticeButton(
      key: const ValueKey('notice-dismiss'),
      focusNode: _close,
      label: spelled ? dismissWords ?? l.commonDismiss : null,
      icon: spelled ? null : Icons.close_rounded,
      name: dismissWords ?? l.commonDismiss,
      onPressed: widget.onDismiss,
    );
    Widget card;
    if (open && film != null) {
      // DSN-032: the new titles as a banner, the buttons under it.
      final pad = widget.tv ? 18.0 : 14.0;
      final glass = PaGlass(
        key: const ValueKey('in-app-notice-glass'),
        level: PaGlassLevel.thick,
        borderRadius: BorderRadius.circular(28),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(28),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NoticeMediaBanner(
                media: media,
                compact: widget.compact,
                tv: widget.tv,
                pageFocus: _page,
                shownId: _shownId,
                paused: _focusIn || _hoverIn,
                onFocus: (v) => setState(() => _pageIn = v),
                onPage: (i) => setState(() => _shownId = media[i].item.id),
                onOpen: (m) => widget.onActivate(m.onOpen),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(pad, 4, pad, pad),
                child: Row(
                  children: [
                    if (media.length > 1)
                      NoticeMediaDots(index: _mediaIndex, count: media.length),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [dismiss, ?action],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      card = PaSpectralEdge(
        radius: 28,
        light: PaEdgeLight.focus,
        gap: 4,
        scale: widget.tv ? 1.25 : 1,
        visible: _pageIn && KFocusLook.of(context),
        child: glass,
      );
    } else {
      card = NoticeCapsule(
        glassKey: const ValueKey('in-app-notice-glass'),
        leading: film == null
            ? NoticeSign(_icon(n.kind).$1, tone: _icon(n.kind).$2)
            : ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Artwork(
                  url: film.item.posterUrl ?? film.item.backdropUrl,
                  seed: film.item.id,
                  style: ArtStyle.poster,
                ),
              ),
        title: film == null ? title : film.item.title,
        detail: film == null
            ? body
            : media.length > 1
            ? '${l.noticeNewInLibrary} · '
                  '${l.noticeMediaPosition(_mediaIndex + 1, media.length)}'
            : l.noticeNewInLibrary,
        titleLines: film == null ? 2 : 1,
        detailLines: film == null ? 2 : 1,
        open: open,
        hug: !widget.compact,
        stack: spelled,
        // A film opens into its picture, words into their whole length.
        onTap: open ? null : () => setState(() => _touched = true),
        tapKey: const ValueKey('notice-more'),
        actions: [if (spelled) dismiss, ?action],
        // A finger swipes it away; a mouse, a tablet and a remote have the
        // cross.
        ends: [if (!spelled && (!widget.compact || action == null)) dismiss],
      );
    }
    // A banner of new titles is a little wider (DSN-032).
    if (!widget.compact) {
      card = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: open && film != null ? 0 : 300,
          maxWidth: film != null ? (widget.tv ? 460 : 420) : double.infinity,
        ),
        child: card,
      );
    }
    Widget out = Semantics(
      key: const ValueKey('in-app-notice'),
      container: true,
      liveRegion: true,
      explicitChildNodes: true,
      onDismiss: widget.onDismiss,
      child: NoticeStackEdge(
        // An open card has the light of its own edge there.
        more: open && film != null ? 0 : widget.more,
        label: l.noticeMore(widget.more),
        child: card,
      ),
    );
    if (KDensity.of(context).isPhone) {
      // Swipe up to close, like a system notification; down where the card
      // stands at the bottom.
      out = GestureDetector(
        // The whole way of the finger counts: a quick flick is over soon
        // after it is recognised (BUG-480).
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragUpdate: (d) => _drag += d.delta.dy,
        onVerticalDragEnd: (d) {
          final out = NoticeRoom.bottom.value == null ? -1 : 1;
          final away = _drag * out > 24 || (d.primaryVelocity ?? 0) * out > 300;
          _drag = 0;
          if (away) widget.onDismiss();
        },
        child: out,
      );
    }
    return MouseRegion(
      onEnter: (_) => _onHover(true),
      onExit: (_) => _onHover(false),
      child: FocusScope(
        node: _scope,
        onFocusChange: _onFocus,
        onKeyEvent: _onKey,
        child: FocusTraversalGroup(child: out),
      ),
    );
  }
}

/// The sign of a notice; a colour only where something is wrong or on air.
(IconData, Color?) _icon(InAppNoticeKind kind) => switch (kind) {
  InAppNoticeKind.library => (Icons.video_library_outlined, null),
  InAppNoticeKind.handoff => (Icons.devices_rounded, null),
  InAppNoticeKind.download => (Icons.download_done_rounded, null),
  InAppNoticeKind.live => (Icons.sensors_rounded, KColors.live),
  InAppNoticeKind.update => (Icons.system_update_alt_rounded, null),
  InAppNoticeKind.remoteInput => (Icons.phonelink_rounded, null),
  InAppNoticeKind.twitchChat => (Icons.forum_outlined, null),
  InAppNoticeKind.remoteDefault => (Icons.public_rounded, null),
  InAppNoticeKind.serverSystem => (Icons.dns_outlined, KColors.statusWarning),
  InAppNoticeKind.disc => (Icons.album_outlined, null),
  InAppNoticeKind.repair => (Icons.healing_outlined, KColors.statusWarning),
  InAppNoticeKind.message => (Icons.info_outline_rounded, KColors.onArt),
  InAppNoticeKind.availability => (
    Icons.cloud_off_outlined,
    KColors.statusWarning,
  ),
};
