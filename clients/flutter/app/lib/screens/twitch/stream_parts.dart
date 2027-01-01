// SPDX-License-Identifier: MPL-2.0
//
// The parts of the "Streams" pages in glass and light (DSN-054). One idea
// carries the group: what is on air is lit, what is not steps back into the
// dark. The frame of the stream is the lamp of its page ([StreamHero],
// [StreamLight]); a person on air is bright, one off air is dim; red is one
// small dot ([LiveMark]) and nothing else.
//
// - [LiveMark]: the dot, with the word or the viewers beside it.
// - [StreamHero]: the frame of a stream across the page, words and actions
//   on its shade.
// - [StreamLight]: a page without a large picture lit by one it shows.
// - [ChoicePill]: a chip that opens a choice as a glass menu.
// - [TabStrip], [TabsAndTools]: tabs in a capsule, alone or as one piece of
//   glass with the tools of the section.
// - [StreamNote]: one sentence and what can be done about it.
// - [StreamShapes]: places of cards that are being read.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAnimatedSwap,
        PaDrop,
        PaGlass,
        PaGlassDrops,
        PaGlassLevel,
        PaGlassStill,
        PaMotion,
        PaWaiting;

import '../../errors/friendly_errors.dart';
import '../../l10n/l10n.dart';
import '../../shell/film_route.dart' show FilmWords;
import '../../shell/glass_nav_bar.dart' show BarBack, PageTopShade;
import '../../shell/shell_bleed.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/art_room.dart';
import '../../widgets/cards.dart' show PageTitle;
import '../../widgets/focusable.dart';
import '../../widgets/glass_pill.dart';
import '../../widgets/hero_art.dart';
import '../../widgets/hero_scrim.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/k_window.dart';
import '../../widgets/liquid_tabs.dart';
import '../../widgets/long_press_menu.dart';
import '../../widgets/thing_row.dart';
import '../../widgets/waiting.dart';
import '../detail_actions.dart' show OnGlass;
import '../detail_sections.dart' show DetailPageBody;

/// Why a download or a recording waits or failed, by the code the core's
/// words start with. Null: its state says all there is to say.
String? twitchJobTrouble(
  AppLocalizations l, {
  String? waitingFor,
  String? error,
}) => switch (waitingFor) {
  'network' => l.offlineStateWaitingNetwork, // l10n-ignore
  'disk_unavailable' => l.offlineStateWaitingDisk, // l10n-ignore
  'disk_reserve' || 'quota' || 'too_large' || 'resources' => // l10n-ignore
  l.offlineStateWaitingSpace,
  _ => switch (error?.split(':').first) {
    null => null,
    'usher_403' => l.twitchSubOnly, // l10n-ignore
    final code => knownErrorText(l, code),
  },
};

/// The one red thing: who has it is on air.
class LiveDot extends StatelessWidget {
  const LiveDot({super.key, this.size = 7, this.breathing = false});

  final double size;

  /// Something is being recorded: the dot breathes slowly.
  final bool breathing;

  @override
  Widget build(BuildContext context) {
    final dot = SizedBox.square(
      dimension: size,
      child: const DecoratedBox(
        decoration: BoxDecoration(color: KColors.live, shape: BoxShape.circle),
      ),
    );
    return breathing ? _Breath(child: dot) : dot;
  }
}

class _Breath extends StatefulWidget {
  const _Breath({required this.child});

  final Widget child;

  @override
  State<_Breath> createState() => _BreathState();
}

class _BreathState extends State<_Breath> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (PaMotion.of(context).reduceMotion) {
      _c
        ..stop()
        ..value = 0;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween<double>(
      begin: 1,
      end: .35,
    ).chain(CurveTween(curve: Curves.easeInOut)).animate(_c),
    child: widget.child,
  );
}

/// «● LIVE», «● 18.4K»: on air, on a dark capsule over a picture, or plain
/// among words ([bare]).
class LiveMark extends StatelessWidget {
  const LiveMark({
    super.key,
    this.word = false,
    this.viewers,
    this.bare = false,
    this.breathing = false,
    this.label,
  });

  /// Says «LIVE».
  final bool word;

  /// The count of viewers, after the dot.
  final Widget? viewers;
  final bool bare;
  final bool breathing;

  /// Instead of «LIVE» («REC»).
  final String? label;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final style = (bare ? theme.labelMedium! : theme.labelSmall!).copyWith(
      color: bare ? KColors.textPrimary : KColors.onArt,
      fontWeight: FontWeight.w600,
      letterSpacing: .2,
      height: 1.2,
    );
    final said = label ?? (word ? context.l10n.twitchLiveBadge : null);
    final row = DefaultTextStyle.merge(
      style: style,
      child: IconTheme.merge(
        data: IconThemeData(color: style.color, size: style.fontSize! * 1.15),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LiveDot(
              size: MediaQuery.textScalerOf(context).scale(d.isTv ? 7 : 6.5),
              breathing: breathing,
            ),
            const SizedBox(width: 5),
            if (said != null) Text(said),
            if (said != null && viewers != null) const SizedBox(width: 7),
            ?viewers,
          ],
        ),
      ),
    );
    if (bare) return row;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: KColors.lens.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(7, 3, 8, 3),
        child: row,
      ),
    );
  }
}

/// A quiet dark capsule over a picture: a length, «deleted in 5 days».
class ArtMark extends StatelessWidget {
  const ArtMark({super.key, required this.child, this.urgent = false});

  final Widget child;

  /// Little time is left: a dot of warning before the words.
  final bool urgent;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: KColors.lens.withValues(alpha: .72),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: DefaultTextStyle.merge(
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: KColors.onArt,
          fontWeight: FontWeight.w600,
          height: 1.2,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        child: urgent
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 12,
                    color: KColors.statusWarning,
                  ),
                  const SizedBox(width: 4),
                  Flexible(child: child),
                ],
              )
            : child,
      ),
    ),
  );
}

/// How far the page stands in from its start edge because something floats
/// there (the people of [TwitchFollowedRail]): pictures run on under it.
class DockInset extends InheritedWidget {
  const DockInset({super.key, required this.start, required super.child});

  final double start;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DockInset>()?.start ?? 0;

  @override
  bool updateShouldNotify(DockInset old) => old.start != start;
}

/// The frame of a stream across the top of a page, its lamp; [words] and
/// [actions] stand on its shade at the bottom.
class StreamHero extends StatelessWidget {
  const StreamHero({
    super.key,
    required this.picture,
    this.poster,
    required this.seed,
    required this.height,
    required this.words,
    this.actions,
    this.top = 0,
    this.bottom,
    this.onTap,
    this.centred = false,
    this.bare = false,
    this.landing = false,
    this.veil = 0,
  });

  /// How far the picture steps back into the dark: nothing is on air there.
  final double veil;

  /// A part of [words] is where the picture that opened the page lands
  /// ([ChannelWords]): they come in by themselves.
  final bool landing;

  /// There is no picture at all: only the words, in the light that was on.
  final bool bare;

  /// The frame; null or empty: [poster], else drawn art of [seed].
  final String? picture;

  /// A narrow picture (the cover of a category).
  final String? poster;
  final String seed;

  /// The least height; large text makes it taller.
  final double height;
  final Widget words;
  final Widget? actions;

  /// Room above the words.
  final double top;
  final double? bottom;

  /// A click on the picture; the remote and screen readers have [actions].
  final VoidCallback? onTap;

  /// Words in the middle (the page of one thing on a phone).
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final start = ShellBleed.startOf(context) + DockInset.of(context);
    final art = HeroFadeOut(
      from: d.isPhone ? .5 : .42,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PaAnimatedSwap(
            fit: StackFit.expand,
            child: HeroArt(
              key: ValueKey('stream-art-$seed-$picture'),
              backdropUrl: picture,
              posterUrl: poster,
              seed: seed,
            ),
          ),
          if (veil > 0)
            ColoredBox(color: KColors.bgBase.withValues(alpha: veil)),
          HeroScrim(
            words:
                DockInset.of(context) +
                d.pageInsets.left +
                (d.isTv ? 520 : 600),
          ),
        ],
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Stack(
        alignment: AlignmentDirectional.bottomStart,
        clipBehavior: Clip.none,
        children: [
          if (!bare)
            PositionedDirectional(
              start: -start,
              top: 0,
              end: 0,
              bottom: 0,
              child: ArtRoomSource(
                backdropUrl: picture,
                posterUrl: poster,
                seed: seed,
                child: ShellBleedArt(child: art),
              ),
            ),
          if (onTap case final open?)
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey('stream-hero-tap'),
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: open,
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              top,
              d.pageInsets.right,
              bottom ?? (d.isTv ? 18 : (d.isCompact(context) ? 16 : 28)),
            ),
            child: Align(
              alignment: centred
                  ? Alignment.bottomCenter
                  : AlignmentDirectional.bottomStart,
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: d.isCompact(context)
                      ? double.infinity
                      : (d.isTv ? 640 : 700),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: centred
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  children: [
                    IgnorePointer(
                      ignoring: onTap != null,
                      child: landing ? words : FilmWords(child: words),
                    ),
                    if (actions case final a?) ...[
                      SizedBox(height: d.isTv ? 14 : 18),
                      // The bar, the tabs and the people beside the page
                      // are glass already: three blurs are the most a
                      // screen has (design system v3, §9).
                      FilmWords(child: PaGlassStill(still: true, child: a)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Lights a page that has no large picture of its own with one of those it
/// shows: the cover or the frame that is being looked at.
class StreamLight extends StatelessWidget {
  const StreamLight({
    super.key,
    this.picture,
    this.poster,
    required this.seed,
    required this.child,
  });

  final String? picture;
  final String? poster;
  final String seed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        PositionedDirectional(
          start: -DockInset.of(context),
          end: 0,
          top: -window.height * .34,
          height: window.height * .5,
          child: IgnorePointer(
            child: ArtRoomSource(
              backdropUrl: picture,
              posterUrl: poster,
              seed: seed,
              child: const SizedBox.expand(),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// One entry of a [ChoicePill].
typedef StreamChoice<T> = ({T value, String label, Key? key});

/// A chip with what is chosen now; it opens the choice as a glass menu next
/// to itself (a sheet in the middle on a TV).
class ChoicePill<T> extends StatelessWidget {
  const ChoicePill({
    super.key,
    required this.name,
    required this.value,
    required this.choices,
    required this.onPicked,
    this.icon,
  });

  /// What is chosen here («Sort»): the name of the menu, for screen readers.
  final String name;
  final T value;
  final List<StreamChoice<T>> choices;
  final ValueChanged<T> onPicked;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final now = choices.where((c) => c.value == value).firstOrNull;
    final label = now?.label ?? name;
    return Builder(
      builder: (context) => KFocusable(
        onActivate: () => _open(context),
        radius: 999,
        light: false,
        focusScale: d.focusScaleButton,
        semanticLabel: '$name: $label',
        builder: (context, focused) {
          final fg = GlassPillSurface.foreground(
            focused: focused,
            selected: false,
          );
          return GlassPillSurface(
            focused: focused,
            selected: false,
            padding: EdgeInsets.fromLTRB(
              d.isTv ? 16 : 14,
              d.isTv ? 6 : 7,
              d.isTv ? 11 : 9,
              d.isTv ? 6 : 7,
            ),
            child: ExcludeSemantics(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: d.type.caption + 4, color: fg),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        fontSize: d.type.caption + 1,
                        color: fg,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: d.type.caption + 6,
                    color: fg,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final picked = await showLongPressMenu<StreamChoice<T>>(
      context,
      label: name,
      anchor: boxOf(context),
      sections: [
        [
          for (final c in choices)
            LongPressMenuAction(
              value: c,
              key: c.key ?? ValueKey('choice-${c.label}'),
              icon: Icons.check_rounded,
              label: c.label,
              selected: c.value == value,
            ),
        ],
      ],
    );
    if (picked != null && context.mounted && picked.value != value) {
      onPicked(picked.value);
    }
  }
}

/// The global box of [context]: where a menu opens from.
Rect? boxOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize || !box.attached) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// A row of chips that scrolls sideways; one group for the remote.
class ChipRow extends StatelessWidget {
  const ChipRow({super.key, required this.children, this.bottom});

  final List<Widget> children;
  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: bottom ?? (d.isTv ? 12 : 16)),
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.only(
            left: d.pageInsets.left,
            right: d.pageInsets.right,
          ),
          child: Row(spacing: 8, children: children),
        ),
      ),
    );
  }
}

/// Tabs in a capsule of their own that stays whole (DSN-054): where they do
/// not fit they scroll inside it, the end that goes on fades, and the chosen
/// one comes into view. [glass] false: the capsule is drawn by the parent
/// ([TabsAndTools]).
class TabStrip extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.children,
    this.glass = true,
    this.maxScale = double.infinity,
  });

  final List<LiquidTab> children;
  final bool glass;

  /// The names do not grow with the text of the system past this.
  final double maxScale;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final _tabs = GlobalKey(debugLabel: 'tab-strip');

  /// Tabs lie past this edge of the capsule.
  bool _before = false, _after = false;

  bool _metrics(ScrollMetrics m) {
    final before = m.extentBefore > 1, after = m.extentAfter > 1;
    if (before != _before || after != _after) {
      setState(() {
        _before = before;
        _after = after;
      });
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final tv = KDensity.of(context).isTv;
    Widget strip = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _metrics(n.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => _metrics(n.metrics),
        child: SingleChildScrollView(
          key: _tabs,
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: widget.maxScale,
            child: LiquidTabs(bare: true, children: widget.children),
          ),
        ),
      ),
    );
    if (_before || _after) {
      const clear = Color(0x00000000), full = Color(0xFF000000); // color-ignore
      strip = ClipRect(
        clipper: const _TallClip(8),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) {
            final fade = (44 / r.width).clamp(0.0, .4);
            return LinearGradient(
              colors: [
                _before ? clear : full,
                full,
                full,
                _after ? clear : full,
              ],
              stops: [.01, fade, 1 - fade, .99],
            ).createShader(r);
          },
          child: strip,
        ),
      );
    }
    if (!widget.glass) return strip;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: PaGlass(
            level: PaGlassLevel.thin,
            edge: tv ? .5 : 1,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        strip,
      ],
    );
  }
}

/// The sides of the box, but not its top and bottom: the line of the focus
/// reaches over them.
class _TallClip extends CustomClipper<Rect> {
  const _TallClip(this.by);

  final double by;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -by, size.width, size.height + by);

  @override
  bool shouldReclip(_TallClip old) => old.by != by;
}

/// The tabs of the section at the start and its round tools at the end: two
/// drops of one surface of glass, one blur (DSN-054).
class TabsAndTools extends StatelessWidget {
  const TabsAndTools({
    super.key,
    required this.tabs,
    required this.tools,
    this.gap = 12,
    this.inset = 3,
  });

  /// A [TabStrip] without glass of its own.
  final Widget tabs;
  final List<Widget> tools;

  /// The least room between the two.
  final double gap;

  /// Between the edge of the glass and the tools.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final places = _Places();
    return _TabsAndTools(
      gap: gap,
      places: places,
      direction: Directionality.of(context),
      children: [
        // Laid out last, painted first.
        LayoutBuilder(
          builder: (context, _) => PaGlassDrops(
            blend: 0,
            edge: KDensity.of(context).isTv ? .5 : 1,
            drops: [
              for (final r in [places.tabs, places.tools])
                if (!r.isEmpty) PaDrop.capsule(r),
            ],
          ),
        ),
        tabs,
        OnGlass(
          child: Padding(
            padding: EdgeInsets.all(tools.isEmpty ? 0 : inset),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: tools,
            ),
          ),
        ),
      ],
    );
  }
}

/// Where the two stand, for the glass under them.
class _Places {
  Rect tabs = Rect.zero;
  Rect tools = Rect.zero;
}

class _TabsAndTools extends MultiChildRenderObjectWidget {
  const _TabsAndTools({
    required this.gap,
    required this.places,
    required this.direction,
    required super.children,
  });

  final double gap;
  final _Places places;
  final TextDirection direction;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTabsAndTools(gap, places, direction);

  @override
  void updateRenderObject(BuildContext context, _RenderTabsAndTools r) => r
    ..gap = gap
    ..places = places
    ..direction = direction
    ..markNeedsLayout();
}

class _HeadPart extends ContainerBoxParentData<RenderBox> {}

class _RenderTabsAndTools extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeadPart>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeadPart> {
  _RenderTabsAndTools(this.gap, this.places, this.direction);

  double gap;
  _Places places;
  TextDirection direction;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeadPart) child.parentData = _HeadPart();
  }

  @override
  void performLayout() {
    final glass = firstChild!, tools = lastChild!;
    final tabs = childAfter(glass)!;
    final width = constraints.maxWidth;
    tools.layout(BoxConstraints(maxWidth: width), parentUsesSize: true);
    tabs.layout(
      BoxConstraints(maxWidth: math.max(0, width - tools.size.width - gap)),
      parentUsesSize: true,
    );
    final height = math.max(tabs.size.height, tools.size.height);
    Rect place(RenderBox b, {required bool atStart}) {
      final left = atStart == (direction == TextDirection.ltr)
          ? 0.0
          : width - b.size.width;
      final at = Offset(left, (height - b.size.height) / 2);
      (b.parentData! as _HeadPart).offset = at;
      return at & b.size;
    }

    places
      ..tabs = place(tabs, atStart: true)
      ..tools = place(tools, atStart: false);
    // The least width says when a place has changed: the glass is built
    // again within this layout, never a frame late.
    glass.layout(
      BoxConstraints(
        minWidth: math.min(width, tabs.size.width),
        maxWidth: width,
        minHeight: height,
        maxHeight: height,
      ),
      parentUsesSize: true,
    );
    (glass.parentData! as _HeadPart).offset = Offset.zero;
    size = constraints.constrain(Size(width, height));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

/// One sentence on the page and, under it, what can be done about it. No
/// frame, no card: it is a line of the page.
class StreamNote extends StatelessWidget {
  const StreamNote({
    super.key,
    required this.text,
    this.icon,
    this.action,
    this.bottom,
  });

  final String text;
  final IconData? icon;
  final Widget? action;
  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(
        left: d.pageInsets.left,
        right: d.pageInsets.right,
        bottom: bottom ?? d.rowGap,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 20, color: KColors.textSecondary),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Text(
                      text,
                      style: theme.bodyLarge?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              if (action case final a?) ...[const SizedBox(height: 16), a],
            ],
          ),
        ),
      ),
    );
  }
}

/// Rows of cards that are being read, in their places. [lead]: a page that
/// will have a picture across its top.
class StreamShapes extends StatelessWidget {
  const StreamShapes({
    super.key,
    this.rows = 2,
    this.lead = false,
    this.aspect = 16 / 9,
    this.width,
  });

  final int rows;
  final bool lead;

  /// Width to height of a card.
  final double aspect;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final w = width ?? d.landscapeWidth;
    final h = w / aspect;
    return PaWaiting(
      label: context.l10n.twitchWaiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (lead)
            Padding(
              padding: EdgeInsets.fromLTRB(
                d.pageInsets.left,
                MediaQuery.sizeOf(context).height * .2,
                d.pageInsets.right,
                d.rowGap * 1.4,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 14,
                children: [
                  WaitingShape(
                    width: d.isPhone ? 240 : 380,
                    height: d.type.display,
                    radius: 10,
                  ),
                  const WaitingShape(width: 190, height: 14, radius: 7),
                  WaitingShape(
                    width: d.isPhone ? 170 : 200,
                    height: 54,
                    radius: 27,
                  ),
                ],
              ),
            ),
          for (var r = 0; r < rows; r++) ...[
            Padding(
              padding: EdgeInsets.fromLTRB(d.pageInsets.left, 6, 0, 14),
              child: const WaitingShape(width: 132, height: 18, radius: 6),
            ),
            SizedBox(
              height: h,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.only(left: d.pageInsets.left),
                itemCount: 9,
                separatorBuilder: (_, _) => SizedBox(width: d.gap),
                itemBuilder: (_, _) => WaitingShape(width: w, height: h),
              ),
            ),
            SizedBox(height: d.rowGap + 34),
          ],
        ],
      ),
    );
  }
}

/// Rows (a picture and two lines) that are being read.
class RowShapes extends StatelessWidget {
  const RowShapes({super.key, this.rows = 5});

  final int rows;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return PaWaiting(
      label: context.l10n.twitchWaiting,
      child: Padding(
        padding: d.pageSides,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 20,
          children: [
            const SizedBox(height: 2),
            for (var i = 0; i < rows; i++)
              Row(
                children: [
                  const WaitingShape(width: 46, height: 46, radius: 23),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      WaitingShape(
                        width: 120.0 + i % 3 * 26,
                        height: 13,
                        radius: 6,
                      ),
                      WaitingShape(
                        width: 190.0 - i % 2 * 34,
                        height: 11,
                        radius: 5,
                      ),
                    ],
                  ),
                ],
              ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

/// The lines of a chat that is being read, the newest at the bottom.
class ChatShapes extends StatelessWidget {
  const ChatShapes({super.key, this.label});

  /// What screen readers hear; by default that the chat is connecting.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    return PaWaiting(
      label: label ?? context.l10n.twitchChatConnecting,
      child: SingleChildScrollView(
        primary: false,
        reverse: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 10,
          children: [
            for (var i = 0; i < 24; i++)
              Row(
                children: [
                  WaitingLine(width: 48.0 + i * 7 % 5 * 9, style: style),
                  const SizedBox(width: 8),
                  Flexible(
                    child: WaitingLine(
                      width: 90.0 + i * 5 % 7 * 24,
                      style: style,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// The page of a phone goes into the dark under the round «Back» that floats
/// in its corner, as it does under the bar of a computer: once it is
/// scrolled nothing of it, glass least of all, runs through the button.
class UnderBack extends StatefulWidget {
  const UnderBack({super.key, required this.child});

  /// The scroll of the page.
  final Widget child;

  @override
  State<UnderBack> createState() => _UnderBackState();
}

class _UnderBackState extends State<UnderBack> {
  final _over = ValueNotifier(false);

  @override
  void dispose() {
    _over.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis == Axis.vertical && n.depth == 0) {
      _over.value = n.metrics.pixels > 24;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final floats =
        !KDensity.of(context).isTv &&
        BarBack.maybeOf(context) == null &&
        Navigator.of(context).canPop();
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: widget.child,
        ),
        if (floats)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: MediaQuery.paddingOf(context).top + 92,
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _over,
                builder: (context, on, child) => AnimatedOpacity(
                  opacity: on ? 1 : 0,
                  duration: PaMotion.of(context).normal,
                  child: child,
                ),
                child: const PageTopShade(),
              ),
            ),
          ),
      ],
    );
  }
}

/// A page opened from another one, without a large picture: «Back» in its
/// usual place, the name as the large line with its quiet actions, then the
/// content. The words keep to a measure on a wide window where [measure] says
/// so.
class StreamPage extends StatelessWidget {
  const StreamPage({
    super.key,
    required this.title,
    required this.children,
    this.actions = const [],
    this.measure,
    this.picture,
    this.poster,
    this.header,
  });

  final String title;

  /// Round quiet buttons at the end of the title.
  final List<Widget> actions;
  final List<Widget> children;

  /// The widest the content goes; null: the whole page.
  final double? measure;

  /// What lights the page ([StreamLight]); null: the light that was on.
  final String? picture;
  final String? poster;

  /// Instead of the title.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    // The round button of a phone floats over the page.
    final corner =
        !d.isTv &&
        BarBack.maybeOf(context) == null &&
        Navigator.of(context).canPop();
    final top = d.safeTop(context) + (corner ? 58 : 0);
    final buttons = actions.isEmpty
        ? null
        : Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: actions);
    // On a phone they stand in the row of «Back», over the title.
    final beside = corner && buttons != null;
    final head =
        header ??
        Stack(
          children: [
            PageTitle(title, top: top, trailing: beside ? null : buttons),
            if (beside)
              Positioned(
                right: d.pageInsets.right,
                top: MediaQuery.paddingOf(context).top + 10,
                child: buttons,
              ),
          ],
        );
    final list = ListView(
      padding: EdgeInsets.only(bottom: d.bottomOf(context) + 32),
      clipBehavior: Clip.none,
      children: [
        if (picture != null || poster != null)
          StreamLight(
            picture: picture,
            poster: poster,
            seed: title,
            child: head,
          )
        else
          head,
        ...children,
      ],
    );
    return Scaffold(
      // A scope of its own: the arrows of the remote stay on this page.
      body: FocusScope(
        child: DetailPageBody(
          child: measure == null
              ? UnderBack(child: list)
              : LayoutBuilder(
                  builder: (context, box) {
                    final side = ((box.maxWidth - measure!) / 2).clamp(
                      0.0,
                      double.infinity,
                    );
                    return UnderBack(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: side),
                        child: list,
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}

/// One of a few things to choose from, each with a word about it, in a small
/// window. Null: closed.
Future<T?> pickInWindow<T extends Object>(
  BuildContext context, {
  Key? key,
  required String title,
  String? message,
  required List<
    ({T value, Key key, IconData icon, String title, String? detail})
  >
  choices,
}) => showKDialog<T>(
  context: context,
  builder: (context) => KWindow(
    key: key,
    title: title,
    message: message,
    actions: [
      KButton(
        label: context.l10n.commonCancel,
        onPressed: () => Navigator.of(context).pop(),
      ),
    ],
    child: Column(
      children: [
        for (final (i, c) in choices.indexed)
          ThingRow(
            key: c.key,
            autofocus: i == 0,
            picture: ThingPicture(icon: c.icon),
            title: c.title,
            detail: c.detail,
            detailLines: 3,
            onTap: () => Navigator.of(context).pop(c.value),
          ),
      ],
    ),
  ),
);

/// A matte field of a page or a window: no line at rest, a quiet one while
/// it is typed in. Its name stands over it.
InputDecoration matteField(BuildContext context, {String? hint}) {
  final d = KDensity.of(context);
  OutlineInputBorder line(Color c) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(d.controlRadius),
    borderSide: BorderSide(color: c),
  );
  return InputDecoration(
    hintText: hint,
    isDense: true,
    filled: true,
    fillColor: KColors.overlay(.09),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    border: line(KColors.overlay(0)),
    enabledBorder: line(KColors.overlay(0)),
    focusedBorder: line(KColors.overlay(.5)),
    errorMaxLines: 3,
  );
}

/// Rows of a page whose words stand on its edge; a wide window does not pull
/// a row and its buttons apart. [filled]: buttons at the end have a body, it
/// ends at the edge of the page.
class PageRows extends StatelessWidget {
  const PageRows({
    super.key,
    required this.children,
    this.filled = false,
    this.maxWidth = 820,
  });

  final List<Widget> children;
  final bool filled;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: d.pageInsets.left - 12,
        right: d.pageInsets.right - (filled ? 0 : 12),
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}
