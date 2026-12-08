// SPDX-License-Identifier: MPL-2.0
//
// The one card of the redesign groundwork (DSN-026, docs/design/
// palette-v2.md «Поведение карточек при наведении»):
//
// 1. At once on hover (a mouse pointer) or remote / keyboard focus the card
//    lifts: it scales up on the focus spring (`card.hover.scale`), gets the
//    focus shadow and, inside a PaCardRow, is painted over its neighbours.
// 2. Held for `motion.preview.delay` (3 s) it opens a small preview popup of
//    liquid glass (PaGlass, DSN-024) beside itself, on the side with more
//    room, and the PaCardRow greys every other card out over
//    `motion.dim.transition` (0.5 s ease-in) down to `motion.dim.saturation`
//    and `motion.dim.brightness`. Leaving the card brings everything back.
// 3. Reduce Motion: no scale (PaMotion), the popup and the greying switch at
//    once; the 3 s delay stays. Touch: no hover and no focus highlight, so a
//    phone never lifts the card nor opens the popup (the long-press menu,
//    UI-063, is the phone's way to the same actions).
//
// Every number is a token: geometry in `card.*` (PaCardStyle), timing in
// `motion.*` (PaMotion, swappable with PaMotionSettings). Existing app cards
// (PosterCard, LandscapeCard) are not migrated here; that is DSN-020.

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'glass.dart';
import 'motion.dart';
import 'tokens.g.dart';

/// Visual state of a [PaCard].
enum PaCardState {
  /// Resting.
  normal,

  /// Remote or keyboard focus (focus highlight is visible).
  focused,

  /// A mouse pointer is over the card.
  hovered,

  /// Being pressed.
  pressed,

  /// Inactive: no [PaCard.onTap] or [PaCard.enabled] is false.
  disabled,
}

/// Geometry of a [PaCard] and its preview popup. Defaults are the `card.*`
/// tokens; a redesign or a screen may swap it with [copyWith] or put a
/// [PaCardTheme] above the cards.
@immutable
class PaCardStyle {
  /// Style from the `card.*` tokens.
  const PaCardStyle({
    this.aspectRatio = PaTokens.cardAspectRatio,
    this.radius,
    this.liftScale = PaTokens.cardHoverScale,
    this.pressScale = PaTokens.cardPressScale,
    this.liftShadow = PaTokens.cardFocusShadow,
    this.disabledOpacity = PaTokens.cardDisabledOpacity,
    this.progressFill = PaTokens.cardProgressFill,
    this.progressTrack,
    this.progressHeight = PaTokens.cardProgressHeight,
    this.previewWidth = PaTokens.cardPreviewWidth,
    this.previewGap = PaTokens.cardPreviewGap,
    this.previewMargin = PaTokens.cardPreviewMargin,
    this.previewRadius = PaTokens.cardPreviewRadius,
    this.previewLevel = PaGlassLevel.regular,
  });

  /// Style of a 2:3 poster card (`poster.*`).
  const PaCardStyle.poster({
    this.radius,
    this.progressTrack,
  })  : aspectRatio = PaTokens.posterAspectRatio,
        liftScale = PaTokens.posterFocusScale,
        pressScale = PaTokens.posterPressScale,
        liftShadow = PaTokens.posterFocusShadow,
        disabledOpacity = PaTokens.cardDisabledOpacity,
        progressFill = PaTokens.posterProgressFill,
        progressHeight = PaTokens.posterProgressHeight,
        previewWidth = PaTokens.cardPreviewWidth,
        previewGap = PaTokens.cardPreviewGap,
        previewMargin = PaTokens.cardPreviewMargin,
        previewRadius = PaTokens.cardPreviewRadius,
        previewLevel = PaGlassLevel.regular;

  /// Width / height of the art (`card.aspect-ratio`, 16:9).
  final double aspectRatio;

  /// Corner radius of the art; null takes `card.radius` of the phone
  /// density (the app passes its own density's value).
  final double? radius;

  /// Scale while hovered or focused (`card.hover.scale`, ×1.06–1.10).
  final double liftScale;

  /// Scale while pressed (`card.press.scale`).
  final double pressScale;

  /// Shadow of the lifted card (`card.focus.shadow`).
  final BoxShadow liftShadow;

  /// Opacity of an inactive card (`card.disabled.opacity`).
  final double disabledOpacity;

  /// Watched part of the progress bar (`card.progress.fill`).
  final Color progressFill;

  /// Unwatched part (`card.progress.track`); null takes the dark scheme's.
  final Color? progressTrack;

  /// Height of the progress bar (`card.progress.height`).
  final double progressHeight;

  /// Width of the preview popup (`card.preview.width`).
  final double previewWidth;

  /// Space between the lifted card and the popup (`card.preview.gap`).
  final double previewGap;

  /// Least distance from the popup to the overlay edge
  /// (`card.preview.margin`).
  final double previewMargin;

  /// Corner radius of the popup (`card.preview.radius`).
  final double previewRadius;

  /// Glass level of the popup.
  final PaGlassLevel previewLevel;

  /// The resolved art radius.
  double get resolvedRadius => radius ?? PaDensity.phone.cardRadius;

  /// The resolved progress track colour.
  Color get resolvedProgressTrack =>
      progressTrack ?? PaColorScheme.dark.cardProgressTrack;

  /// A copy with the given fields replaced.
  PaCardStyle copyWith({
    double? aspectRatio,
    double? radius,
    double? liftScale,
    double? pressScale,
    BoxShadow? liftShadow,
    double? disabledOpacity,
    Color? progressFill,
    Color? progressTrack,
    double? progressHeight,
    double? previewWidth,
    double? previewGap,
    double? previewMargin,
    double? previewRadius,
    PaGlassLevel? previewLevel,
  }) =>
      PaCardStyle(
        aspectRatio: aspectRatio ?? this.aspectRatio,
        radius: radius ?? this.radius,
        liftScale: liftScale ?? this.liftScale,
        pressScale: pressScale ?? this.pressScale,
        liftShadow: liftShadow ?? this.liftShadow,
        disabledOpacity: disabledOpacity ?? this.disabledOpacity,
        progressFill: progressFill ?? this.progressFill,
        progressTrack: progressTrack ?? this.progressTrack,
        progressHeight: progressHeight ?? this.progressHeight,
        previewWidth: previewWidth ?? this.previewWidth,
        previewGap: previewGap ?? this.previewGap,
        previewMargin: previewMargin ?? this.previewMargin,
        previewRadius: previewRadius ?? this.previewRadius,
        previewLevel: previewLevel ?? this.previewLevel,
      );

  @override
  bool operator ==(Object other) =>
      other is PaCardStyle &&
      other.aspectRatio == aspectRatio &&
      other.radius == radius &&
      other.liftScale == liftScale &&
      other.pressScale == pressScale &&
      other.liftShadow == liftShadow &&
      other.disabledOpacity == disabledOpacity &&
      other.progressFill == progressFill &&
      other.progressTrack == progressTrack &&
      other.progressHeight == progressHeight &&
      other.previewWidth == previewWidth &&
      other.previewGap == previewGap &&
      other.previewMargin == previewMargin &&
      other.previewRadius == previewRadius &&
      other.previewLevel == previewLevel;

  @override
  int get hashCode => Object.hash(
        aspectRatio,
        radius,
        liftScale,
        pressScale,
        liftShadow,
        disabledOpacity,
        progressFill,
        progressTrack,
        progressHeight,
        previewWidth,
        previewGap,
        previewMargin,
        previewRadius,
        previewLevel,
      );
}

/// The [PaCardStyle] for the cards below it.
class PaCardTheme extends InheritedWidget {
  /// [style] for every [PaCard] in [child] that has no own style.
  const PaCardTheme({super.key, required this.style, required super.child});

  /// The style in effect.
  final PaCardStyle style;

  /// The closest style, or the token defaults.
  static PaCardStyle of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaCardTheme>()?.style ??
      const PaCardStyle();

  @override
  bool updateShouldNotify(PaCardTheme old) => style != old.style;
}

/// Which side of the card the preview popup is on.
enum PaCardPreviewSide {
  /// Left of the card.
  left,

  /// Right of the card.
  right,
}

/// Chooses the side of the popup: the one with more room between [card] and
/// the edges of [bounds]; a tie goes to the reading direction's end.
PaCardPreviewSide paCardPreviewSide(
  Rect card,
  Rect bounds,
  TextDirection direction,
) {
  final left = card.left - bounds.left;
  final right = bounds.right - card.right;
  if (left == right) {
    return direction == TextDirection.rtl
        ? PaCardPreviewSide.left
        : PaCardPreviewSide.right;
  }
  return right > left ? PaCardPreviewSide.right : PaCardPreviewSide.left;
}

/// Coordination of the cards of one row (see PaCardRow): which card is lifted
/// (painted on top) and which one shows its preview (the others grey out).
///
/// Changes made while the framework builds or lays out (a card disabled
/// while hovered, a card leaving the tree) are announced after the frame.
class PaCardGroup extends ChangeNotifier {
  Object? _lifted;
  Object? _previewing;
  bool _disposed = false;
  bool _pending = false;

  void _changed() {
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      notifyListeners();
      return;
    }
    if (_pending) return;
    _pending = true;
    binding.addPostFrameCallback((_) {
      _pending = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// The card painted over its neighbours, or null.
  Object? get lifted => _lifted;

  /// The card whose preview popup is open, or null.
  Object? get previewing => _previewing;

  /// Whether some other card than [card] shows its preview.
  bool dims(Object card) => _previewing != null && _previewing != card;

  /// [card] lifted or lowered.
  void setLifted(Object card, bool value) {
    final next = value ? card : (_lifted == card ? null : _lifted);
    if (next == _lifted) return;
    _lifted = next;
    _changed();
  }

  /// [card] opened or closed its preview.
  void setPreviewing(Object card, bool value) {
    final next = value ? card : (_previewing == card ? null : _previewing);
    if (next == _previewing) return;
    _previewing = next;
    _changed();
  }
}

/// Puts a [PaCardGroup] above cards that are not in a PaCardRow (a grid, a
/// custom layout), so they grey out together too.
class PaCardGroupScope extends InheritedNotifier<PaCardGroup> {
  /// [group] for the cards in [child].
  const PaCardGroupScope({
    super.key,
    required PaCardGroup group,
    required super.child,
  }) : super(notifier: group);

  /// The closest group, or null (a lone card dims nothing).
  static PaCardGroup? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaCardGroupScope>()?.notifier;
}

/// Greys [child] out by [amount] (0 — as is, 1 — down to [saturation] and
/// [brightness]). Nothing is composited at 0.
class PaDim extends StatelessWidget {
  /// Greys [child] out by [amount].
  const PaDim({
    super.key,
    required this.amount,
    required this.saturation,
    required this.brightness,
    required this.child,
  });

  /// 0…1.
  final double amount;

  /// Saturation left at [amount] 1 (`motion.dim.saturation`).
  final double saturation;

  /// Brightness left at [amount] 1 (`motion.dim.brightness`).
  final double brightness;

  final Widget child;

  /// The colour matrix for [amount].
  static List<double> matrix(
      double amount, double saturation, double brightness) {
    final s = 1 + (saturation - 1) * amount;
    final b = 1 + (brightness - 1) * amount;
    final m = PaGlass.saturationMatrix(s);
    for (final row in const [0, 5, 10]) {
      for (var i = 0; i < 3; i++) {
        m[row + i] *= b;
      }
    }
    return m;
  }

  @override
  Widget build(BuildContext context) {
    if (amount <= 0) return child;
    return ColorFiltered(
      colorFilter: ColorFilter.matrix(matrix(amount, saturation, brightness)),
      child: child,
    );
  }
}

/// A card: art with badges, a live slot and progress, a title and a
/// subtitle; lifts on hover and focus, opens a glass preview after the
/// token delay and greys its row's other cards out (see the file comment).
///
/// ```dart
/// PaCardRow(children: [
///   for (final s in streams)
///     PaCard(
///       width: 280,
///       art: Image.network(s.thumbnail, fit: BoxFit.cover),
///       badges: [LiveBadge()],
///       live: ViewerCount(s.viewers),
///       title: Text(s.title),
///       subtitle: Text(s.channel),
///       onTap: () => open(s),
///       previewBuilder: (context) => StreamPreview(s),
///     ),
/// ])
/// ```
class PaCard extends StatefulWidget {
  /// A card around [art].
  const PaCard({
    super.key,
    required this.art,
    this.badges = const <Widget>[],
    this.live,
    this.progress,
    this.title,
    this.subtitle,
    this.width,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.previewBuilder,
    this.focusNode,
    this.autofocus = false,
    this.semanticLabel,
    this.style,
  });

  /// The picture (poster, thumbnail, live frame); filled to the art box.
  final Widget art;

  /// Badges over the top start corner of the art (LIVE, 4K, HDR…).
  final List<Widget> badges;

  /// The live slot over the bottom start corner of the art: viewer count,
  /// uptime (TWI-044 RollingCount goes here).
  final Widget? live;

  /// Watched part 0…1; null hides the bar.
  final double? progress;

  /// Title under the art (one line, ellipsis).
  final Widget? title;

  /// Subtitle under the title (one line, ellipsis).
  final Widget? subtitle;

  /// Width of the card; null takes the incoming constraints.
  final double? width;

  /// Activation: tap, click, OK / Enter on a remote or keyboard.
  final VoidCallback? onTap;

  /// Long press (the phone menu, UI-063).
  final VoidCallback? onLongPress;

  /// False makes the card inactive even with [onTap].
  final bool enabled;

  /// Content of the preview popup (on glass); null — no popup.
  final WidgetBuilder? previewBuilder;

  /// Focus node of the card.
  final FocusNode? focusNode;

  /// Take focus on first build.
  final bool autofocus;

  /// Label for screen readers; null reads the title and subtitle.
  final String? semanticLabel;

  /// Geometry; null takes [PaCardTheme.of].
  final PaCardStyle? style;

  /// The state of the closest card for its slots (a title may brighten on
  /// focus), or null outside a card.
  static PaCardState? stateOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PaCardStateScope>()?.state;

  @override
  State<PaCard> createState() => _PaCardState();
}

class _PaCardState extends State<PaCard> with TickerProviderStateMixin {
  final OverlayPortalController _portal = OverlayPortalController();
  late final AnimationController _preview = AnimationController(vsync: this)
    ..addStatusListener(_onPreviewStatus);
  late final AnimationController _dim = AnimationController(vsync: this);
  late final AnimationController _lift = AnimationController(vsync: this);
  final GlobalKey _cardKey = GlobalKey();

  bool _hovered = false;
  bool _focusShown = false;
  bool _pressed = false;
  bool _overPopup = false;
  Timer? _open;
  Timer? _close;
  PaCardGroup? _group;
  PaMotion _motion = const PaMotion();

  bool get _enabled => widget.enabled && widget.onTap != null;
  bool get _lifted => _enabled && (_hovered || _focusShown);
  bool get _wantsPreview =>
      _enabled && widget.previewBuilder != null && (_lifted || _overPopup);

  PaCardState get _state {
    if (!_enabled) return PaCardState.disabled;
    if (_pressed) return PaCardState.pressed;
    if (_focusShown) return PaCardState.focused;
    if (_hovered) return PaCardState.hovered;
    return PaCardState.normal;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = PaMotion.of(context);
    final group = PaCardGroupScope.maybeOf(context);
    if (!identical(group, _group)) {
      _group?.removeListener(_onGroup);
      _leaveGroup(_group);
      _group = group?..addListener(_onGroup);
      _onGroup();
    }
  }

  @override
  void didUpdateWidget(PaCard old) {
    super.didUpdateWidget(old);
    if (!_enabled) {
      _hovered = _focusShown = _pressed = _overPopup = false;
    }
    _sync();
  }

  @override
  void dispose() {
    _open?.cancel();
    _close?.cancel();
    _group?.removeListener(_onGroup);
    _leaveGroup(_group);
    _preview.dispose();
    _dim.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _leaveGroup(PaCardGroup? g) {
    g?.setLifted(this, false);
    g?.setPreviewing(this, false);
  }

  void _onGroup() {
    final dimmed = _group?.dims(this) ?? false;
    final t = _motion.dim;
    if (dimmed && _dim.status != AnimationStatus.forward && _dim.value < 1) {
      _dim.animateTo(1, duration: t.duration, curve: t.curve);
    } else if (!dimmed &&
        _dim.status != AnimationStatus.reverse &&
        _dim.value > 0) {
      _dim.animateBack(0, duration: t.duration, curve: t.curve);
    }
  }

  void _set(VoidCallback change) {
    if (!mounted) return;
    setState(change);
    _sync();
  }

  /// Brings the lift, the timers and the popup in line with the state.
  void _sync() {
    final lifted = _lifted;
    final shadow = _motion.press;
    if (lifted && _lift.status != AnimationStatus.forward && _lift.value < 1) {
      _lift.animateTo(1, duration: shadow.duration, curve: shadow.curve);
    } else if (!lifted &&
        _lift.status != AnimationStatus.reverse &&
        _lift.value > 0) {
      _lift.animateBack(0,
          duration: _motion.focusOut, curve: _motion.decelerate);
    }

    if (_wantsPreview) {
      _close?.cancel();
      _close = null;
      if (_portal.isShowing && _preview.status != AnimationStatus.reverse) {
        // Already open (or opening).
      } else if (_portal.isShowing) {
        _showPreview(); // Re-entered while closing.
      } else {
        _open ??= Timer(_motion.previewDelay, () {
          _open = null;
          if (mounted && _wantsPreview) _showPreview();
        });
      }
    } else {
      _open?.cancel();
      _open = null;
      if (_portal.isShowing &&
          _close == null &&
          _preview.status != AnimationStatus.reverse) {
        // A short grace lets the pointer cross the gap to the popup.
        _close = Timer(_motion.tokens.durationFast, () {
          _close = null;
          if (mounted && !_wantsPreview) _hidePreview();
        });
      }
    }
    _group?.setLifted(this, lifted);
  }

  void _showPreview() {
    if (!_portal.isShowing) _portal.show();
    final t = _motion.previewIn;
    _preview.animateTo(1, duration: t.duration, curve: t.curve);
    _group?.setPreviewing(this, true);
    if (mounted) setState(() {});
  }

  void _hidePreview() {
    final t = _motion.previewOut;
    _group?.setPreviewing(this, false);
    if (_preview.value == 0 || t.duration == Duration.zero) {
      _preview.value = 0;
      _portal.hide();
      if (mounted) setState(() {});
      return;
    }
    _preview.animateBack(0, duration: t.duration, curve: t.curve);
  }

  void _onPreviewStatus(AnimationStatus s) {
    if (s == AnimationStatus.dismissed && _portal.isShowing) {
      _portal.hide();
      if (mounted) setState(() {});
    }
  }

  void _onFocusHighlight(bool value) {
    if (value == _focusShown) return;
    _set(() => _focusShown = value);
    // A remote moving focus along a row scrolls the card into view.
    if (value && Scrollable.maybeOf(context) != null) {
      Scrollable.ensureVisible(
        context,
        duration: _motion.normal,
        curve: _motion.standard,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? PaCardTheme.of(context);
    final state = _state;
    final radius = BorderRadius.circular(style.resolvedRadius);

    Widget art = ClipRRect(
      borderRadius: radius,
      child: AspectRatio(
        aspectRatio: style.aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.art,
            if (widget.badges.isNotEmpty)
              PositionedDirectional(
                top: PaTokens.cardInset,
                start: PaTokens.cardInset,
                child: Wrap(
                  spacing: PaTokens.cardBadgeGap,
                  runSpacing: PaTokens.cardBadgeGap,
                  children: widget.badges,
                ),
              ),
            if (widget.live != null)
              PositionedDirectional(
                bottom: PaTokens.cardInset +
                    (widget.progress != null ? style.progressHeight : 0),
                start: PaTokens.cardInset,
                child: widget.live!,
              ),
            if (widget.progress != null)
              PositionedDirectional(
                start: 0,
                end: 0,
                bottom: 0,
                height: style.progressHeight,
                child: _Progress(
                  value: widget.progress!.clamp(0.0, 1.0),
                  fill: style.progressFill,
                  track: style.resolvedProgressTrack,
                ),
              ),
          ],
        ),
      ),
    );

    // The shadow grows with the lift (instant under Reduce Motion: the
    // durations are zero, the shadow is not motion).
    art = AnimatedBuilder(
      animation: _lift,
      child: art,
      builder: (context, child) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: _lift.value > 0
              ? [BoxShadow.lerp(null, style.liftShadow, _lift.value)!]
              : null,
        ),
        child: child,
      ),
    );

    art = PaSpringScale(
      active: _pressed || _lifted,
      scale: _pressed ? style.pressScale : style.liftScale,
      child: art,
    );

    Widget card = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KeyedSubtree(key: _cardKey, child: art),
        if (widget.title != null || widget.subtitle != null)
          const SizedBox(height: PaTokens.cardTextGap),
        if (widget.title != null)
          DefaultTextStyle.merge(
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: widget.title!,
          ),
        if (widget.subtitle != null)
          DefaultTextStyle.merge(
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: widget.subtitle!,
          ),
      ],
    );

    if (widget.width != null) card = SizedBox(width: widget.width, child: card);

    card = AnimatedBuilder(
      animation: _dim,
      child: card,
      builder: (context, child) => PaDim(
        amount: _dim.value,
        saturation: _motion.dimSaturation,
        brightness: _motion.dimBrightness,
        child: child!,
      ),
    );

    if (state == PaCardState.disabled) {
      card = Opacity(opacity: style.disabledOpacity, child: card);
    }

    card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _enabled ? (_) => _set(() => _pressed = true) : null,
      onTapUp: _enabled ? (_) => _set(() => _pressed = false) : null,
      onTapCancel: _enabled ? () => _set(() => _pressed = false) : null,
      onTap: _enabled ? widget.onTap : null,
      onLongPress: _enabled ? widget.onLongPress : null,
      child: card,
    );

    card = FocusableActionDetector(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      enabled: _enabled,
      mouseCursor: _enabled ? SystemMouseCursors.click : MouseCursor.defer,
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap?.call();
            return null;
          },
        ),
      },
      onShowFocusHighlight: _onFocusHighlight,
      // Hover is any mouse pointer over the card; FocusableActionDetector's
      // own hover highlight also waits for the keyboard highlight mode.
      child: MouseRegion(
        onEnter: (_) {
          if (_enabled && !_hovered) _set(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) _set(() => _hovered = false);
        },
        child: card,
      ),
    );

    card = Semantics(
      container: true,
      button: true,
      enabled: _enabled,
      label: widget.semanticLabel,
      child: card,
    );

    return _PaCardStateScope(
      state: state,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (context) => _buildPopup(context, style),
        child: card,
      ),
    );
  }

  Widget _buildPopup(BuildContext context, PaCardStyle style) {
    final box = _cardKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null || !box.hasSize) {
      return const SizedBox.shrink();
    }
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    // The popup sits beside the lifted card, not the resting one.
    final rest = topLeft & box.size;
    final s = _motion.scale(style.liftScale);
    final anchor = Rect.fromCenter(
      center: rest.center,
      width: rest.width * s,
      height: rest.height * s,
    );
    final bounds = Offset.zero & overlay.size;
    final side = paCardPreviewSide(
      anchor,
      bounds,
      Directionality.maybeOf(context) ?? TextDirection.ltr,
    );

    Widget popup = PaGlass(
      level: style.previewLevel,
      borderRadius: BorderRadius.circular(style.previewRadius),
      child: widget.previewBuilder!(context),
    );
    popup = MouseRegion(
      onEnter: (_) => _set(() => _overPopup = true),
      onExit: (_) => _set(() => _overPopup = false),
      child: popup,
    );
    // The popup never takes remote focus: D-pad keeps moving between cards.
    popup = ExcludeFocus(child: popup);
    popup = AnimatedBuilder(
      animation: _preview,
      child: popup,
      builder: (context, child) {
        final t = _preview.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.scale(
            scale: 0.96 + 0.04 * t,
            alignment: side == PaCardPreviewSide.right
                ? AlignmentDirectional.centerStart.resolve(TextDirection.ltr)
                : AlignmentDirectional.centerEnd.resolve(TextDirection.ltr),
            child: child,
          ),
        );
      },
    );

    return CustomSingleChildLayout(
      delegate: _PreviewLayout(
        anchor: anchor,
        side: side,
        width: style.previewWidth,
        gap: style.previewGap,
        margin: style.previewMargin,
      ),
      child: KeyedSubtree(
        key: ValueKey<String>('pa-card-preview-${side.name}'),
        child: popup,
      ),
    );
  }
}

class _PaCardStateScope extends InheritedWidget {
  const _PaCardStateScope({required this.state, required super.child});

  final PaCardState state;

  @override
  bool updateShouldNotify(_PaCardStateScope old) => state != old.state;
}

class _Progress extends StatelessWidget {
  const _Progress({
    required this.value,
    required this.fill,
    required this.track,
  });

  final double value;
  final Color fill;
  final Color track;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: track,
        child: FractionallySizedBox(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: value,
          child: ColoredBox(color: fill),
        ),
      );
}

/// Places the popup beside [anchor] on [side], clamped into the overlay
/// with [margin]; vertically it starts at the card's top.
class _PreviewLayout extends SingleChildLayoutDelegate {
  _PreviewLayout({
    required this.anchor,
    required this.side,
    required this.width,
    required this.gap,
    required this.margin,
  });

  final Rect anchor;
  final PaCardPreviewSide side;
  final double width;
  final double gap;
  final double margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxW = (constraints.maxWidth - 2 * margin).clamp(0.0, width);
    final maxH =
        (constraints.maxHeight - 2 * margin).clamp(0.0, double.infinity);
    return BoxConstraints(minWidth: maxW, maxWidth: maxW, maxHeight: maxH);
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = side == PaCardPreviewSide.right
        ? anchor.right + gap
        : anchor.left - gap - child.width;
    final maxX = size.width - margin - child.width;
    x = x.clamp(margin, maxX < margin ? margin : maxX);
    var y = anchor.top;
    final maxY = size.height - margin - child.height;
    y = y.clamp(margin, maxY < margin ? margin : maxY);
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_PreviewLayout old) =>
      anchor != old.anchor ||
      side != old.side ||
      width != old.width ||
      gap != old.gap ||
      margin != old.margin;
}

/// The redesign-v2 hover behaviour of [PaCard] (steps 2 and 3 of the file
/// comment) for a card that keeps its own focus, gestures and lift (the
/// app's poster and landscape cards, which also carry context menus, TV
/// sounds and haptics): while [active] (a pointer over it or a visible
/// focus) it is the lifted card of its [PaCardGroupScope]; held for
/// `motion.preview.delay` it opens [previewBuilder] on glass beside itself
/// and the group's other cards grey out; it greys out itself while another
/// card of the group shows its preview.
///
/// Touch never makes a card [active], so a phone keeps the long-press menu
/// (UI-063) instead of the preview.
class PaCardHover extends StatefulWidget {
  /// Hover behaviour around [child].
  const PaCardHover({
    super.key,
    required this.active,
    required this.child,
    this.previewBuilder,
    this.style,
  });

  /// Pointer over the card or its focus shown.
  final bool active;

  /// The card.
  final Widget child;

  /// Content of the preview popup (on glass); null — no popup, the card
  /// only takes part in the grey-out.
  final WidgetBuilder? previewBuilder;

  /// Popup geometry and the lift the popup keeps clear of; null takes
  /// [PaCardTheme.of].
  final PaCardStyle? style;

  @override
  State<PaCardHover> createState() => _PaCardHoverState();
}

class _PaCardHoverState extends State<PaCardHover>
    with TickerProviderStateMixin {
  final OverlayPortalController _portal = OverlayPortalController();
  late final AnimationController _preview = AnimationController(vsync: this)
    ..addStatusListener(_onPreviewStatus);
  late final AnimationController _dim = AnimationController(vsync: this);
  final GlobalKey _cardKey = GlobalKey();

  bool _overPopup = false;
  Timer? _open;
  Timer? _close;
  PaCardGroup? _group;
  PaMotion _motion = const PaMotion();

  bool get _wantsPreview =>
      widget.previewBuilder != null && (widget.active || _overPopup);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = PaMotion.of(context);
    final group = PaCardGroupScope.maybeOf(context);
    if (!identical(group, _group)) {
      _group?.removeListener(_onGroup);
      _leaveGroup(_group);
      _group = group?..addListener(_onGroup);
      _onGroup();
    }
    _sync();
  }

  @override
  void didUpdateWidget(PaCardHover old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active ||
        old.previewBuilder != widget.previewBuilder) {
      _sync();
    }
  }

  @override
  void dispose() {
    _open?.cancel();
    _close?.cancel();
    _group?.removeListener(_onGroup);
    _leaveGroup(_group);
    _preview.dispose();
    _dim.dispose();
    super.dispose();
  }

  void _leaveGroup(PaCardGroup? g) {
    g?.setLifted(this, false);
    g?.setPreviewing(this, false);
  }

  void _onGroup() {
    final dimmed = _group?.dims(this) ?? false;
    final t = _motion.dim;
    if (dimmed && _dim.status != AnimationStatus.forward && _dim.value < 1) {
      _dim.animateTo(1, duration: t.duration, curve: t.curve);
    } else if (!dimmed &&
        _dim.status != AnimationStatus.reverse &&
        _dim.value > 0) {
      _dim.animateBack(0, duration: t.duration, curve: t.curve);
    }
  }

  void _sync() {
    if (_wantsPreview) {
      _close?.cancel();
      _close = null;
      if (_portal.isShowing && _preview.status != AnimationStatus.reverse) {
        // Already open (or opening).
      } else if (_portal.isShowing) {
        _showPreview();
      } else {
        _open ??= Timer(_motion.previewDelay, () {
          _open = null;
          if (mounted && _wantsPreview) _showPreview();
        });
      }
    } else {
      _open?.cancel();
      _open = null;
      if (_portal.isShowing &&
          _close == null &&
          _preview.status != AnimationStatus.reverse) {
        _close = Timer(_motion.tokens.durationFast, () {
          _close = null;
          if (mounted && !_wantsPreview) _hidePreview();
        });
      }
    }
    _group?.setLifted(this, widget.active);
  }

  void _showPreview() {
    if (!_portal.isShowing) _portal.show();
    final t = _motion.previewIn;
    _preview.animateTo(1, duration: t.duration, curve: t.curve);
    _group?.setPreviewing(this, true);
    if (mounted) setState(() {});
  }

  void _hidePreview() {
    final t = _motion.previewOut;
    _group?.setPreviewing(this, false);
    if (_preview.value == 0 || t.duration == Duration.zero) {
      _preview.value = 0;
      _portal.hide();
      if (mounted) setState(() {});
      return;
    }
    _preview.animateBack(0, duration: t.duration, curve: t.curve);
  }

  void _onPreviewStatus(AnimationStatus s) {
    if (s == AnimationStatus.dismissed && _portal.isShowing) {
      _portal.hide();
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? PaCardTheme.of(context);
    final card = AnimatedBuilder(
      animation: _dim,
      child: KeyedSubtree(key: _cardKey, child: widget.child),
      builder: (context, child) => PaDim(
        amount: _dim.value,
        saturation: _motion.dimSaturation,
        brightness: _motion.dimBrightness,
        child: child!,
      ),
    );
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) => _buildPopup(context, style),
      child: card,
    );
  }

  Widget _buildPopup(BuildContext context, PaCardStyle style) {
    final box = _cardKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null ||
        overlay == null ||
        !box.hasSize ||
        widget.previewBuilder == null) {
      return const SizedBox.shrink();
    }
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final rest = topLeft & box.size;
    final s = _motion.scale(style.liftScale);
    final anchor = Rect.fromCenter(
      center: rest.center,
      width: rest.width * s,
      height: rest.height * s,
    );
    final side = paCardPreviewSide(
      anchor,
      Offset.zero & overlay.size,
      Directionality.maybeOf(context) ?? TextDirection.ltr,
    );
    Widget popup = PaGlass(
      level: style.previewLevel,
      borderRadius: BorderRadius.circular(style.previewRadius),
      child: widget.previewBuilder!(context),
    );
    popup = MouseRegion(
      onEnter: (_) {
        _overPopup = true;
        _sync();
      },
      onExit: (_) {
        _overPopup = false;
        _sync();
      },
      child: popup,
    );
    // The popup never takes remote focus: D-pad keeps moving between cards.
    popup = ExcludeFocus(child: popup);
    popup = AnimatedBuilder(
      animation: _preview,
      child: popup,
      builder: (context, child) {
        final t = _preview.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.scale(
            scale: 0.96 + 0.04 * t,
            alignment: side == PaCardPreviewSide.right
                ? Alignment.centerLeft
                : Alignment.centerRight,
            child: child,
          ),
        );
      },
    );
    return CustomSingleChildLayout(
      delegate: _PreviewLayout(
        anchor: anchor,
        side: side,
        width: style.previewWidth,
        gap: style.previewGap,
        margin: style.previewMargin,
      ),
      child: KeyedSubtree(
        key: ValueKey<String>('pa-card-preview-${side.name}'),
        child: popup,
      ),
    );
  }
}
