// SPDX-License-Identifier: MPL-2.0
//
// The segmented control of redesign v2 (DSN-039, owner note 9 of
// 2026-12-09): tab pills on one glass capsule with a liquid «bubble» under
// the selected tab. On a switch the bubble flows to the new tab like a drop
// of liquid glass (iOS 26 segmented control): the leading edge springs
// ahead, the trailing edge follows on a softer, later spring, the drop
// flattens a little while it is stretched and wobbles as it settles; a jump
// over several tabs stretches it further. «Уменьшить движение» (the OS flag
// or the app's own): a plain cross-fade instead.
//
// One shared widget for every exclusive tab row: the season tabs of a show,
// the Twitch tabs, the music tabs and sections, the Twitch archive tabs.
// Multi-select filter chips stay [FilterPill]s (they are not tabs).
//
// The bubble is one [CustomPainter] behind the tabs, in its own repaint
// boundary: a frame of the travel repaints only the bubble. The tabs keep
// their own focus fill and scale (TV, keyboard, mouse) above it.

import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel, PaMotion;

import '../theme/kinolune_theme.dart';
import 'comes_to_chosen.dart';
import 'focusable.dart';
import 'glass_pill.dart' show MatteSurface;

/// The look of a [LiquidTabs].
enum LiquidTone {
  /// Over art (the backdrop of a show page): a light glass bubble, the
  /// labels in the colour on art.
  art,

  /// On a page: the same lens, the size of the chips.
  accent,
}

/// A row of exclusive tabs on one glass capsule with the liquid bubble under
/// the selected one (DSN-039).
///
/// The selected tab is the first of [children] with [LiquidTab.selected];
/// none selected: no bubble.
class LiquidTabs extends StatefulWidget {
  const LiquidTabs({
    super.key,
    required this.children,
    this.tone = LiquidTone.accent,
    this.wrap = false,
    this.matte = false,
    this.glassKey,
    this.bare = false,
  });

  /// The glass under the tabs is drawn by who holds them (DSN-054: one
  /// surface with the tools beside them, or a capsule they scroll in).
  final bool bare;

  final List<LiquidTab> children;
  final LiquidTone tone;

  /// Many tabs wrap onto more lines of the same panel (the seasons of a
  /// long show); else one line (put it in a horizontal scroll view when it
  /// may not fit).
  final bool wrap;

  /// A matte capsule instead of glass, as the chips have (DSN-053): for tabs
  /// that lie on the page below its picture, where a blur shows nothing.
  final bool matte;

  /// Key of the glass panel (tests, catalog).
  final Key? glassKey;

  /// How long the travel is drawn; the springs have settled by then.
  static const travel = Duration(milliseconds: 1000);

  /// The cross-fade under «Уменьшить движение»: not motion, so it stays
  /// soft (palette-v2: «мгновенным, но мягким»).
  static const fade = Duration(milliseconds: 180);

  @override
  State<LiquidTabs> createState() => LiquidTabsState();
}

/// State of [LiquidTabs]; public for the frame checks of the tests.
class LiquidTabsState extends State<LiquidTabs>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: LiquidTabs.travel,
    value: 1,
  );

  /// Ticks when the tabs are laid out again (a window resize, a wrap onto
  /// another line): the bubble follows its tab without a travel.
  final _layout = _Tick();
  final _stack = GlobalKey(debugLabel: 'liquid-tabs');
  final _keys = <Object, GlobalKey>{};

  int? _to;
  int _jumps = 1;
  Rect? _fromRect;
  bool _crossFade = false;

  /// The cross-fade (Reduce Motion): the bubbles fading out with their
  /// opacity when it began, and the opacity the new one starts from — a
  /// switch during a fade picks every bubble up where it is, nothing pops.
  List<(Rect, double)> _fadeOut = const [];
  double _fadeInFrom = 0;

  /// The bubble as last painted (where a new travel starts from).
  Rect? _shown;

  int? get _selected {
    final i = widget.children.indexWhere((t) => t.selected);
    return i < 0 ? null : i;
  }

  @override
  void initState() {
    super.initState();
    _to = _selected;
    // Opened at a tab that lies past the edge.
    if (_to case final i? when i > 0) _bringIntoView(i, at: true);
  }

  @override
  void didUpdateWidget(LiquidTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _selected;
    if (next == _to) return;
    final from = _to;
    // The bubble as it is drawn at this moment (mid-travel or mid-fade).
    final now = _frame();
    _to = next;
    if (from == null || next == null || _shown == null) {
      _fromRect = null;
      _anim.value = 1;
      return;
    }
    _bringIntoView(next);
    _fromRect = _shown;
    _jumps = (next - from).abs();
    _crossFade = PaMotion.of(context).reduceMotion;
    if (_crossFade) {
      final target = _rectOf(next);
      final out = <(Rect, double)>[];
      var start = 0.0;
      for (final (r, o) in now) {
        if (r == target) {
          start = math.max(start, o);
        } else if (o > 0) {
          out.add((r, o));
        }
      }
      _fadeOut = out;
      _fadeInFrom = start;
    }
    _anim.duration = _crossFade ? LiquidTabs.fade : LiquidTabs.travel;
    _anim.forward(from: 0);
  }

  @override
  void dispose() {
    _anim.dispose();
    _layout.dispose();
    super.dispose();
  }

  /// A long row lies in a horizontal scroll view: the chosen tab comes to
  /// its middle, so the ones on both sides can be reached (DSN-054).
  void _bringIntoView(int i, {bool at = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final row = Scrollable.maybeOf(context, axis: Axis.horizontal);
      final tab = _keyFor(i).currentContext?.findRenderObject();
      if (row == null || tab == null || !tab.attached) return;
      final still = at || PaMotion.of(context).reduceMotion;
      // Only this row: the page itself does not move.
      row.position.ensureVisible(
        tab,
        alignment: .5,
        // Short: while the row glides, a tap on it only stops it.
        duration: still ? Duration.zero : const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  GlobalKey _keyFor(int i) {
    final k = widget.children[i].key;
    return _keys.putIfAbsent(k ?? i, () => GlobalKey(debugLabel: 'tab-$i'));
  }

  /// The tab [i] in the coordinates of the panel, or null before layout.
  Rect? _rectOf(int? i) {
    if (i == null || i >= widget.children.length) return null;
    final stack = _stack.currentContext?.findRenderObject() as RenderBox?;
    final tab = _keyFor(i).currentContext?.findRenderObject() as RenderBox?;
    if (stack == null || tab == null || !stack.hasSize || !tab.hasSize) {
      return null;
    }
    return tab.localToGlobal(Offset.zero, ancestor: stack) & tab.size;
  }

  /// The bubble as it is drawn now: (rect in the panel, opacity) pairs —
  /// one while it travels or rests, two during the cross-fade.
  @visibleForTesting
  List<(Rect, double)> get debugFrame => _frame();

  /// The tab [i] in the coordinates of the panel.
  @visibleForTesting
  Rect? debugTabRect(int i) => _rectOf(i);

  /// The frame of the bubble to paint now: (rect, opacity) pairs.
  List<(Rect, double)> _frame() {
    final to = _rectOf(_to);
    if (to == null) {
      _shown = null;
      return const [];
    }
    final from = _fromRect;
    final t = _anim.value;
    if (from == null || !_anim.isAnimating && t >= 1) {
      _shown = to;
      return [(to, 1)];
    }
    if (_crossFade) {
      final frame = [
        for (final (r, o) in _fadeOut) (r, o * (1 - t)),
        (to, _fadeInFrom + (1 - _fadeInFrom) * t),
      ];
      // A travel that interrupts the fade starts from the clearest bubble.
      _shown = frame.reduce((a, b) => b.$2 >= a.$2 ? b : a).$1;
      return frame;
    }
    final seconds = t * LiquidTabs.travel.inMicroseconds / 1e6;
    final r = LiquidBubble.at(from, to, seconds, jumps: _jumps);
    _shown = r;
    return [(r, 1)];
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final pad = d.isTv ? 6.0 : 4.0;
    final radius = widget.wrap
        ? BorderRadius.circular(d.isTv ? 26 : 22)
        : BorderRadius.circular(999);
    final tabs = [
      for (var i = 0; i < widget.children.length; i++)
        KeyedSubtree(key: _keyFor(i), child: widget.children[i]),
    ];
    // DSN-053: the chosen one lies under a lens, as in the navigation. White
    // is the focus.
    final fill = switch (widget.tone) {
      LiquidTone.art => KColors.onArt.withValues(alpha: .18),
      LiquidTone.accent => KColors.overlay(.18),
    };
    return _LiquidScope(
      tone: widget.tone,
      // The glass is a background, not a wrapper: in the blur mode PaGlass
      // clips its child, and a focused tab grows past the panel (TV).
      child: Stack(
        key: _stack,
        clipBehavior: Clip.none,
        children: [
          if (!widget.bare)
            Positioned.fill(
              child: widget.matte
                  ? MatteSurface(
                      key: widget.glassKey,
                      borderRadius: radius,
                      child: const SizedBox.expand(),
                    )
                  : PaGlass(
                      key: widget.glassKey,
                      level: PaGlassLevel.thin,
                      borderRadius: radius,
                    ),
            ),
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                key: const ValueKey('liquid-bubble'),
                painter: _BubblePainter(
                  frame: _frame,
                  repaint: Listenable.merge([_anim, _layout]),
                  fill: fill,
                  sheen: KColors.onArt,
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.all(pad),
            child: _OnLayout(
              onLayout: _layout.tick,
              child: RepaintBoundary(
                child: ComesToChosen(
                  chosen: _selected ?? -1,
                  count: tabs.length,
                  child: FocusTraversalGroup(
                    child: widget.wrap
                        ? Wrap(spacing: 4, runSpacing: 4, children: tabs)
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 4,
                            children: tabs,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The shape of the bubble during a travel (DSN-039): pure, so the frames
/// are testable.
abstract final class LiquidBubble {
  /// The leading edge: quick, a little overshoot (≈8 %).
  static final lead = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 380,
    ratio: .62,
  );

  /// The trailing edge: softer and later, so the drop stretches.
  static final trail = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 260,
    ratio: .7,
  );

  /// How long the trailing edge waits: longer over more tabs, so a jump
  /// over several tabs stretches the drop further.
  static double trailDelay(int jumps) =>
      .04 + .03 * (math.min(math.max(jumps, 1), 5) - 1);

  /// The most the drop flattens while stretched (a share of its height).
  static const squash = .16;

  /// The most it swells while compressed on the rebound.
  static const swell = .08;

  /// The bubble [seconds] after it left [from] for [to], [jumps] tabs away.
  static Rect at(Rect from, Rect to, double seconds, {int jumps = 1}) {
    final pLead = SpringSimulation(lead, 0, 1, 0).x(seconds);
    final ts = seconds - trailDelay(jumps);
    final pTrail = ts <= 0 ? 0.0 : SpringSimulation(trail, 0, 1, 0).x(ts);
    final right = to.center.dx >= from.center.dx;
    double lerp(double a, double b, double p) => a + (b - a) * p;
    var left = right
        ? lerp(from.left, to.left, pTrail)
        : lerp(from.left, to.left, pLead);
    var rightEdge = right
        ? lerp(from.right, to.right, pLead)
        : lerp(from.right, to.right, pTrail);
    final pMid = (pLead + pTrail) / 2;
    final restWidth = lerp(from.width, to.width, pMid);
    final restHeight = lerp(from.height, to.height, pMid);
    // Never thinner than a dot of its own height.
    if (rightEdge - left < restHeight) {
      final c = (left + rightEdge) / 2;
      left = c - restHeight / 2;
      rightEdge = c + restHeight / 2;
    }
    final stretch = restWidth <= 0
        ? 0.0
        : (rightEdge - left - restWidth) / restWidth;
    final k = stretch >= 0
        ? 1 - squash * math.min(stretch, 1)
        : 1 + swell * math.min(-stretch / .5, 1);
    final height = restHeight * k;
    final cy = lerp(from.center.dy, to.center.dy, pMid);
    return Rect.fromLTRB(left, cy - height / 2, rightEdge, cy + height / 2);
  }
}

class _BubblePainter extends CustomPainter {
  _BubblePainter({
    required this.frame,
    required super.repaint,
    required this.fill,
    required this.sheen,
  });

  final List<(Rect, double)> Function() frame;
  final Color fill;

  /// The light of the glass: a highlight on the top half and a hairline rim.
  final Color sheen;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (r, opacity) in frame()) {
      if (opacity <= 0 || r.isEmpty) continue;
      final rr = RRect.fromRectAndRadius(
        r,
        Radius.circular(r.shortestSide / 2),
      );
      canvas.drawRRect(
        rr,
        Paint()..color = fill.withValues(alpha: fill.a * opacity),
      );
      canvas.drawRRect(
        rr,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              sheen.withValues(alpha: .16 * opacity),
              sheen.withValues(alpha: 0),
            ],
            stops: const [0, .55],
          ).createShader(r),
      );
      canvas.drawRRect(
        rr.deflate(.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = sheen.withValues(alpha: .14 * opacity),
      );
    }
  }

  @override
  bool shouldRepaint(_BubblePainter old) =>
      old.fill != fill || old.sheen != sheen || old.frame != frame;
}

class _Tick extends ChangeNotifier {
  void tick() => notifyListeners();
}

/// Calls [onLayout] after every layout of [child].
class _OnLayout extends SingleChildRenderObjectWidget {
  const _OnLayout({required this.onLayout, super.child});

  final VoidCallback onLayout;

  @override
  _RenderOnLayout createRenderObject(BuildContext context) =>
      _RenderOnLayout(onLayout);

  @override
  void updateRenderObject(BuildContext context, _RenderOnLayout r) =>
      r.onLayout = onLayout;
}

class _RenderOnLayout extends RenderProxyBox {
  _RenderOnLayout(this.onLayout);

  VoidCallback onLayout;

  @override
  void performLayout() {
    super.performLayout();
    onLayout();
  }
}

class _LiquidScope extends InheritedWidget {
  const _LiquidScope({required this.tone, required super.child});

  final LiquidTone tone;

  static LiquidTone of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LiquidScope>()?.tone ??
      LiquidTone.accent;

  @override
  bool updateShouldNotify(_LiquidScope old) => old.tone != tone;
}

/// A tab of [LiquidTabs]: a label (optionally with a leading icon); the
/// bubble of the panel marks the selected one, the tab draws only its focus.
class LiquidTab extends StatelessWidget {
  const LiquidTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.onMenu,
    this.focusNode,
    this.onFocusChange,
    this.semanticLabel,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final ValueChanged<bool>? onFocusChange;

  /// Long press, right click, the menu key or a held OK (the watched marks
  /// of a season, UI-049).
  final ValueChanged<Offset>? onMenu;
  final FocusNode? focusNode;

  /// Read by screen readers instead of [label].
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final tone = _LiquidScope.of(context);
    final theme = Theme.of(context);
    final art = tone == LiquidTone.art;
    return KFocusable(
      focusNode: focusNode,
      onFocusChange: onFocusChange,
      onActivate: onTap,
      onContextMenu: onMenu,
      radius: 999,
      light: false,
      focusScale: d.focusScaleButton,
      semanticLabel: semanticLabel ?? label,
      selected: selected,
      builder: (context, focused) {
        final fg = focused
            ? KColors.focusLabel
            : switch ((art, selected)) {
                (true, true) => KColors.onArt,
                // Grey does not keep 4.5:1 on thin glass over a bright picture.
                (true, false) => KColors.textPrimary,
                (false, _) => KColors.textPrimary,
              };
        final style = art
            ? theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600)
            : theme.textTheme.labelLarge?.copyWith(
                fontSize: d.type.caption + 1,
                fontWeight: FontWeight.w500,
              );
        return AnimatedContainer(
          duration: KMotion.focus,
          padding: art
              // A season tab is at least 48 px high to touch (a11y).
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10)
              : EdgeInsets.symmetric(
                  horizontal: d.isTv ? 16 : 14,
                  vertical: d.isTv ? 6 : 7,
                ),
          decoration: BoxDecoration(
            color: focused ? KColors.focusFill : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          // The label turns as the bubble arrives, not at the tap.
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: fg),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            builder: (context, color, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: d.type.caption + 4, color: color),
                  const SizedBox(width: 6),
                ],
                ExcludeSemantics(
                  // One weight in every state: the tab keeps its width when
                  // it is picked, so its neighbours (and the bubble) do not
                  // jump.
                  child: Text(label, style: style?.copyWith(color: color)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
