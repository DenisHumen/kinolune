// SPDX-License-Identifier: MPL-2.0
//
// The page of what is being listened to (DSN-054): music and audiobooks have
// the same one. The cover is its film and its lamp: it stands in the middle,
// large, and lights the room; the words are under it, the line and the
// controls of the video player at the bottom. The queue, the lyrics or the
// chapters open beside the cover — on a phone the cover steps up into the
// corner to make room for them. One spring drives that, so a second touch
// in the middle turns it round.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart' show PaFold, PaMotion;

import '../play_request.dart';
import '../ui/focus_button.dart';
import '../ui/scrubber.dart';
import '../ui/tokens.dart';
import '../video/player_bar.dart';

/// Lights the room of the app with the cover of a track: [child] is where
/// the lamp stands.
typedef CoverLamp = Widget Function(PlayRequest track, Widget child);

/// How a [PlayingStage] is laid out.
enum PlayingLayout {
  /// Upright: the cover over the words and the controls.
  tall,

  /// A phone on its side: the cover left of them.
  side,

  /// A computer, a tablet on its side, a TV: the cover in the middle, the
  /// controls across the bottom.
  wide;

  static PlayingLayout of(Size s) => s.height < 480 && s.width > s.height
      ? PlayingLayout.side
      : s.width < 700 || s.height > s.width * 1.1
      ? PlayingLayout.tall
      : PlayingLayout.wide;
}

/// Buttons of the stage in the sizes of a layout of the player bar.
typedef StageButtons = List<Widget> Function(PlayerBarLayout layout);

class PlayingStage extends StatefulWidget {
  const PlayingStage({
    super.key,
    required this.cover,
    required this.title,
    this.titleKey,
    this.subtitle,
    this.detail,
    this.note,
    required this.line,
    required this.transport,
    this.modes = _none,
    this.tools = _none,
    this.panel,
    required this.heading,
    this.from,
    required this.closeLabel,
    this.playing = true,
    this.tv = false,
    this.lamp,
    this.landing,
    this.below,
    this.activity,
  });

  /// A TV: a strip along the lower edge, what plays next (DSN-071).
  final Widget? below;

  /// Tells of input that is no key of a keyboard: a gamepad, a phone. A TV
  /// left alone keeps only the cover, the name and the line.
  final Listenable? activity;

  /// How long a TV is left alone before that.
  static const restAfter = Duration(seconds: 30);

  static List<Widget> _none(PlayerBarLayout _) => const [];

  /// The square picture; the stage rounds and shades it.
  final Widget cover;

  final String title;
  final Key? titleKey;
  final String? subtitle;

  /// A second quiet line: the chapter of a book.
  final Widget? detail;

  /// A quiet plate under the words: the format of the stream.
  final Widget? note;

  /// The line of time.
  final Widget line;

  /// Previous … play … next; play in the middle.
  final StageButtons transport;

  /// Two at most (shuffle, repeat): on both sides of the transport on a
  /// phone, together on the left elsewhere.
  final StageButtons modes;

  /// What else there is: lyrics, output, queue.
  final StageButtons tools;

  /// Open beside the cover; null: only the cover. The last one stays while
  /// it closes.
  final Widget? panel;

  /// «Now Playing», and what it plays from.
  final String heading;
  final String? from;
  final String closeLabel;

  /// The cover steps back a little on pause.
  final bool playing;
  final bool tv;

  /// Makes a box of the page the lamp of the room (the app's light).
  final Widget Function(Widget child)? lamp;

  /// Marks the cover as the place where the picture that was touched lands.
  final Widget Function(Widget cover, double radius)? landing;

  @override
  State<PlayingStage> createState() => _PlayingStageState();
}

class _PlayingStageState extends State<PlayingStage>
    with SingleTickerProviderStateMixin {
  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 210,
    ratio: .92,
  );

  /// 0: only the cover; 1: the panel is open.
  late final _open = AnimationController.unbounded(
    vsync: this,
    value: widget.panel == null ? 0 : 1,
  );
  Widget? _panel;

  /// The panel is the same one in every layout: it keeps its tab and its
  /// place when an iPhone Duo opens or closes (UI-080).
  final _panelKey = GlobalKey();
  Animation<double>? _route;

  @override
  void initState() {
    super.initState();
    _panel = widget.panel;
    _open.addListener(_settled);
    if (widget.tv) {
      HardwareKeyboard.instance.addHandler(_onKey);
      widget.activity?.addListener(_wake);
      _wake();
    }
    // A page that opens at once has no frame of its animation to tell.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _arrive();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context)?.animation;
    if (route != _route) {
      _route?.removeListener(_arrive);
      _route = route?..addListener(_arrive);
      _arrive();
    }
  }

  @override
  void didUpdateWidget(PlayingStage old) {
    super.didUpdateWidget(old);
    if (widget.panel != null) _panel = widget.panel;
    if (widget.tv && widget.activity != old.activity) {
      old.activity?.removeListener(_wake);
      widget.activity?.addListener(_wake);
    }
    if ((old.panel == null) == (widget.panel == null)) return;
    final to = widget.panel == null ? 0.0 : 1.0;
    if (PaMotion.of(context).reduceMotion) {
      _open.value = to;
      return;
    }
    _open.animateWith(
      SpringSimulation(
        _spring,
        _open.value,
        to,
        _open.velocity,
        snapToEnd: true,
      ),
    );
  }

  /// A closed panel is gone: nothing of it is read or focused.
  void _settled() {
    if (widget.panel == null && _open.value <= .001 && _panel != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.panel == null) setState(() => _panel = null);
      });
    }
  }

  // ------------------------------------------------- a TV that is left alone

  bool _resting = false;
  Timer? _rest;

  bool _onKey(KeyEvent _) {
    _wake();
    return false; // Never takes the key.
  }

  void _wake() {
    _rest?.cancel();
    _rest = Timer(PlayingStage.restAfter, () {
      // Somebody reads the lyrics or the queue.
      if (mounted && widget.panel == null) setState(() => _resting = true);
    });
    if (_resting && mounted) setState(() => _resting = false);
  }

  /// Round the buttons, the line and the strip of a TV, from top to bottom:
  /// «Down» goes to the first thing of the next one, «Up» to where it was.
  late final _rows = [
    for (final name in const ['buttons', 'line', 'next'])
      FocusNode(
        debugLabel: 'stage-$name',
        canRequestFocus: false,
        skipTraversal: true,
      ),
  ];
  final _was = <int, FocusNode?>{};

  Widget _row(int n, Widget child) => Focus(
    focusNode: _rows[n],
    onKeyEvent: (_, e) {
      if (e is KeyUpEvent) return KeyEventResult.ignored;
      final to = switch (e.logicalKey) {
        LogicalKeyboardKey.arrowDown => n + 1,
        LogicalKeyboardKey.arrowUp => n - 1,
        _ => -1,
      };
      if (to < 0 || to >= _rows.length) return KeyEventResult.ignored;
      final there = _rows[to].traversalDescendants;
      final was = _was[to];
      final node = to < n && there.contains(was) ? was : there.firstOrNull;
      if (node == null) return KeyEventResult.ignored;
      _was[n] = FocusManager.instance.primaryFocus;
      node.requestFocus();
      return KeyEventResult.handled;
    },
    child: child,
  );

  /// What a TV left alone does not show.
  Widget _awake(Widget child) => AnimatedOpacity(
    opacity: _resting ? 0 : 1,
    duration: PaMotion.of(context).duration(const Duration(milliseconds: 600)),
    child: child,
  );

  /// The words and the controls come when the cover is nearly in its place
  /// and leave before it does.
  bool _here = true;

  void _arrive() {
    // The first frame of a new page is laid out off the stage, with its
    // animation at the end.
    final hidden = ModalRoute.of(context)?.offstage ?? false;
    final here =
        PaMotion.of(context).reduceMotion ||
        (!hidden && (_route?.value ?? 1) > .55);
    if (here == _here) return;
    _here = here;
    if (!mounted) return;
    // Told while the tree is built when the route is new.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _route?.removeListener(_arrive);
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.activity?.removeListener(_wake);
    _rest?.cancel();
    for (final row in _rows) {
      row.dispose();
    }
    _open.dispose();
    super.dispose();
  }

  Widget _words(Widget child) => AnimatedOpacity(
    opacity: _here ? 1 : 0,
    duration: PaMotion.of(context).duration(const Duration(milliseconds: 220)),
    curve: Curves.easeOut,
    alwaysIncludeSemantics: true,
    child: child,
  );

  double get _scale => MediaQuery.textScalerOf(context).scale(16) / 16;

  static double _phase(double t, double from, double to) =>
      Curves.easeOut.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest;
      final layout = PlayingLayout.of(size);
      final pad = MediaQuery.paddingOf(context);
      // UI-080: half open, the cover lies on one side of the fold, the words
      // and the controls on the other; nothing stands on it.
      final fold = size == MediaQuery.sizeOf(context)
          ? PaFold.of(context)
          : null;
      final strip = fold?.bounds.translate(-pad.left, -pad.top);
      final book = fold != null && !fold.horizontal;
      return Stack(
        fit: StackFit.expand,
        children: [
          // The lamp is a strip across the page, not the cover itself: its
          // light has no edge at the sides of a wide window.
          if (widget.lamp case final lamp?)
            Positioned(
              left: 0,
              right: 0,
              // From behind the cover, so its light falls on the words too.
              top: size.height * (layout == PlayingLayout.tall ? .12 : .06),
              height: size.height * (layout == PlayingLayout.tall ? .5 : .62),
              child: IgnorePointer(
                child: ExcludeSemantics(child: lamp(const SizedBox.expand())),
              ),
            ),
          Padding(
            padding: pad,
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              removeBottom: true,
              removeLeft: true,
              removeRight: true,
              child: AnimatedBuilder(
                animation: _open,
                builder: (context, _) {
                  final t = _open.value;
                  if (widget.tv) return _sofa(t);
                  if (book) return _side(t, fold: strip);
                  return switch (layout) {
                    PlayingLayout.tall => _tall(t, fold: strip),
                    PlayingLayout.side => _side(t),
                    PlayingLayout.wide => _wide(t),
                  };
                },
              ),
            ),
          ),
        ],
      );
    },
  );

  // ------------------------------------------------------------------ parts

  Widget _cover(double side, {double pause = .86, double t = 0}) {
    final motion = PaMotion.of(context);
    final radius = (side * .05).clamp(8.0, 22.0);
    final picture = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: AspectRatio(aspectRatio: 1, child: widget.cover),
    );
    return AnimatedScale(
      // The small cover beside the words keeps its size.
      scale: widget.playing
          ? 1
          : motion.scale(pause + (1 - pause) * t.clamp(0, 1)),
      duration: motion.duration(const Duration(milliseconds: 420)),
      curve: Curves.easeOutBack,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: .5),
              blurRadius: side * .16,
              spreadRadius: -side * .03,
              offset: Offset(0, side * .06),
            ),
          ],
        ),
        child: widget.landing?.call(picture, radius) ?? picture,
      ),
    );
  }

  /// The words are on the lit room: white and nearly white, never grey.
  static Color get quiet => PaTokens.text.withValues(alpha: .76);

  Widget _title({required bool centred, required double size, int lines = 2}) {
    final align = centred ? TextAlign.center : TextAlign.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            widget.title,
            key: widget.titleKey,
            maxLines: lines,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
            style: TextStyle(
              color: PaTokens.text,
              fontSize: size,
              height: 1.14,
              fontWeight: FontWeight.w700,
              letterSpacing: -size * .022,
            ),
          ),
        ),
        if (widget.subtitle case final s? when s.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: size * .16),
            child: Text(
              s,
              maxLines: lines == 1 ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              textAlign: align,
              style: TextStyle(
                color: quiet,
                fontSize: math.max(13, size * .56),
                height: 1.25,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        if (lines > 1) ...[
          if (widget.detail case final d?)
            Padding(
              padding: EdgeInsets.only(top: size * .36),
              child: d,
            ),
          if (widget.note case final n?)
            Padding(
              padding: EdgeInsets.only(top: size * .4),
              child: n,
            ),
        ],
      ],
    );
  }

  Widget _top({List<Widget> trailing = const [], bool heading = true}) =>
      SizedBox(
        height: math.max(56, 40 * _scale),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              FocusIconButton(
                key: const ValueKey('stage-close'),
                icon: Icons.keyboard_arrow_down_rounded,
                tooltip: widget.closeLabel,
                size: 44,
                iconSize: 30,
                // The page itself, whatever is open on it.
                onPressed: () => Navigator.of(context).pop(),
              ),
              Expanded(
                child: _words(
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (heading)
                        Flexible(
                          child: Text(
                            widget.heading,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: quiet,
                              fontSize: 12,
                              height: 1.3,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      if (widget.from case final from?
                          when heading && _scale < 1.6)
                        Flexible(
                          child: Text(
                            from,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: PaTokens.text,
                              fontSize: 13,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (trailing.isEmpty) const SizedBox(width: 48) else ...trailing,
            ],
          ),
        ),
      );

  Widget _panelBox(double t) => IgnorePointer(
    ignoring: widget.panel == null,
    child: Opacity(
      opacity: _phase(t, .35, .95),
      child: ExcludeFocus(
        excluding: widget.panel == null,
        child: KeyedSubtree(
          key: _panelKey,
          child: _panel ?? const SizedBox.shrink(),
        ),
      ),
    ),
  );

  Widget _bar(
    PlayerBarLayout layout, {
    List<Widget> leading = const [],
    List<Widget> trailing = const [],
  }) => FocusTraversalGroup(
    child: PlayerBarRow(
      layout: layout,
      visible: _here,
      transport: widget.transport(layout),
      leading: leading,
      trailing: trailing,
    ),
  );

  // ------------------------------------------------------------------- tall

  Widget _tall(double t, {Rect? fold}) => LayoutBuilder(
    builder: (context, c) {
      const layout = PlayerBarLayout.phone;
      final modes = widget.modes(layout);
      final tools = widget.tools(layout);
      final big = c.maxWidth >= 600;
      final titleSize = big ? 32.0 : 26.0;
      final words =
          (titleSize * 1.14 * 2 + titleSize * .56 * 1.25 * 2) * _scale +
          (widget.detail == null ? 0 : 40 * _scale) +
          (widget.note == null ? 0 : 30 * _scale) +
          24;
      // With large text or in a low window the page scrolls instead of
      // squeezing the cover out.
      // Large text wants more air under the last row too; the cover gives
      // way so that the buttons need no scrolling on a small phone.
      final large = (_scale - 1).clamp(0.0, 1.0);
      final foot = 12 + 20 * large;
      final least =
          56 +
          (200 - 50 * large) +
          words +
          48 +
          64 +
          (tools.isEmpty ? 0 : 56) +
          28 +
          foot;
      final height = math.max(c.maxHeight, least);
      // How tall the cover's part is over a fold across the page.
      final head = math.max(56.0, 40 * _scale);
      final above = fold != null && fold.top - head >= 160 + 16
          ? fold.top - head - 16
          : null;
      final side = big ? 40.0 : 24.0;
      Widget narrow(Widget child) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: child,
        ),
      );
      final shown = (1 - t).clamp(0.0, 1.0);
      final under = <Widget>[
        if (shown > 0)
          ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: shown,
              child: Opacity(
                opacity: _phase(shown, .5, 1),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(side, 18, side, 0),
                  child: _words(_title(centred: true, size: titleSize)),
                ),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(side, 6, side, 0),
          child: narrow(_words(widget.line)),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: narrow(
            _bar(
              layout,
              leading: modes.take(1).toList(),
              trailing: modes.skip(1).toList(),
            ),
          ),
        ),
        if (tools.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(side, 8, side, 0),
            child: narrow(
              _words(
                FocusTraversalGroup(
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 14,
                    children: tools,
                  ),
                ),
              ),
            ),
          ),
        SizedBox(height: foot),
      ];
      if (above != null) {
        final rest = c.maxHeight - fold!.bottom - 16;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _top(),
            SizedBox(height: above, child: _tallArea(t, side)),
            SizedBox(height: fold.height + 32),
            Expanded(
              child: SingleChildScrollView(
                key: const ValueKey('stage-scroll'),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: math.max(rest, 0)),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: under,
                  ),
                ),
              ),
            ),
          ],
        );
      }
      return SingleChildScrollView(
        key: const ValueKey('stage-scroll'),
        physics: least > c.maxHeight + .5
            ? null
            : const NeverScrollableScrollPhysics(),
        child: SizedBox(
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _top(),
              Expanded(child: _tallArea(t, side)),
              ...under,
            ],
          ),
        ),
      );
    },
  );

  Widget _tallArea(double t, double side) => LayoutBuilder(
    builder: (context, a) {
      final big = math.max(
        40.0,
        math.min(math.min(a.maxWidth - 2 * side, a.maxHeight - 12), 620.0),
      );
      const small = 60.0;
      final at = Rect.lerp(
        Rect.fromCenter(
          center: Offset(a.maxWidth / 2, a.maxHeight / 2 + 2),
          width: big,
          height: big,
        ),
        Rect.fromLTWH(side, 6, small, small),
        t,
      )!;
      final head = math.max(small, 48 * _scale);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          if (_panel != null)
            Positioned(
              left: side - 12,
              right: side - 12,
              top: head + 20,
              bottom: 0,
              child: _panelBox(t),
            ),
          if (t > .02)
            Positioned(
              left: side + small + 16,
              right: side,
              top: 6,
              height: head,
              child: Opacity(
                opacity: _phase(t, .55, 1),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _title(centred: false, size: 18, lines: 1),
                ),
              ),
            ),
          Positioned.fromRect(
            rect: at,
            child: _cover(at.width, t: t),
          ),
        ],
      );
    },
  );

  // ------------------------------------------------------------------- side

  /// [fold]: a fold down the middle; the columns keep off it.
  Widget _side(double t, {Rect? fold}) => LayoutBuilder(
    builder: (context, c) {
      const layout = PlayerBarLayout.phone;
      final modes = widget.modes(layout);
      final height = c.maxHeight;
      final column = fold == null ? null : math.max(fold.left - 24 - 16, 120.0);
      final square = math.min(
        (height - 72).clamp(120.0, 380.0),
        column ?? double.infinity,
      );
      return Column(
        children: [
          // The heading would stand on the fold.
          _top(trailing: widget.tools(layout), heading: fold == null),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Row(
                children: [
                  SizedBox(
                    width:
                        column ??
                        square + (c.maxWidth * .42 - square) * t.clamp(0, 1),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (_panel != null) _panelBox(t),
                        IgnorePointer(
                          ignoring: t > .5,
                          child: Opacity(
                            opacity: 1 - _phase(t, 0, .5),
                            child: Center(
                              child: SizedBox.square(
                                dimension: square,
                                child: _cover(square),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: fold == null ? 24 : fold.width + 32),
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _words(_title(centred: true, size: 24)),
                            const SizedBox(height: 4),
                            _words(widget.line),
                            _bar(
                              layout,
                              leading: modes.take(1).toList(),
                              trailing: modes.skip(1).toList(),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  // --------------------------------------------------------------------- TV

  /// DSN-071 (docs/design/tv-mode.md 10.7): the cover on the left, the words,
  /// the controls and the line beside it, what plays next along the lower
  /// edge. A panel takes the place of the words, and these go under the
  /// cover, which gets smaller.
  Widget _sofa(double t) => LayoutBuilder(
    builder: (context, c) {
      // A large interface makes the canvas smaller.
      final k = (c.maxHeight / 540).clamp(.6, 1.2);
      final open = t.clamp(0.0, 1.0);
      double mix(double from, double to) => (from + (to - from) * open) * k;
      final side = c.maxWidth * (40 / 960);
      final cover = mix(320, 230);
      final right = side + 360 * k;
      final wide = c.maxWidth - right - side;
      const layout = PlayerBarLayout.tv;
      final controls = 132 * k;
      final gap = SizedBox(width: 10 * k);
      final beside = _phase(1 - open, .35, .95);
      return Stack(
        children: [
          Positioned(
            left: side,
            top: mix(90, 56),
            width: cover,
            height: cover,
            child: _cover(cover, pause: .96),
          ),
          Positioned(
            left: side + (right - side) * (1 - open),
            top: mix(90, 304),
            width: wide + (320 * k - wide) * open,
            height: mix(178, 170),
            child: Align(
              alignment: AlignmentDirectional(-1, -open),
              // Large text gives way before it runs into the controls.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  width: wide + (320 * k - wide) * open,
                  child: _words(_title(centred: false, size: mix(28.5, 21))),
                ),
              ),
            ),
          ),
          if (_panel != null)
            Positioned(
              left: right,
              width: wide,
              top: 40 * k,
              bottom: controls + 44 * k,
              child: Transform.translate(
                offset: Offset(36 * (1 - open), 0),
                child: _panelBox(t),
              ),
            ),
          Positioned(
            left: right,
            width: wide,
            bottom: mix(130, 32),
            height: controls,
            child: _words(
              Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: _awake(
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: _row(
                          0,
                          Row(
                            children: [
                              ...widget.transport(layout),
                              gap,
                              gap,
                              ...widget.modes(layout),
                              ...widget.tools(layout),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: 6 * k),
                  _row(1, widget.line),
                ],
              ),
            ),
          ),
          if (widget.below case final below? when beside > 0)
            Positioned(
              left: 0,
              right: 0,
              bottom: 12 * k,
              height: 104 * k,
              child: IgnorePointer(
                ignoring: widget.panel != null,
                child: ExcludeFocus(
                  excluding: widget.panel != null,
                  child: Opacity(
                    opacity: beside,
                    child: _words(_awake(_row(2, below))),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  // ------------------------------------------------------------------- wide

  Widget _wide(double t) => LayoutBuilder(
    builder: (context, c) {
      final layout = widget.tv ? PlayerBarLayout.tv : PlayerBarLayout.touch;
      final side = widget.tv
          ? c.maxWidth * .05
          : math.max(32.0, c.maxWidth * .04);
      // Large text in a low window: the page scrolls.
      final least =
          (widget.tv ? 26 : 56) +
          (widget.tv ? 130 : 180) +
          (widget.tv ? 120 : 150) * _scale +
          130 * layout.scale;
      final height = math.max(c.maxHeight, least);
      final open = t.clamp(0.0, 1.0);
      return SingleChildScrollView(
        key: const ValueKey('stage-scroll'),
        physics: least > c.maxHeight + .5
            ? null
            : const NeverScrollableScrollPhysics(),
        child: SizedBox(
          height: height,
          child: Column(
            children: [
              if (widget.tv) const SizedBox(height: 26) else _top(),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, a) {
                    final half = a.maxWidth * .5;
                    final most = math.min(a.maxHeight * .74, 620.0);
                    // Beside a panel the cover may not outgrow its half.
                    final cover =
                        most + (math.min(most, half - side - 40) - most) * open;
                    final titleSize = widget.tv
                        ? 30.0
                        : (a.maxHeight * .062).clamp(26.0, 42.0);
                    return Stack(
                      children: [
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: a.maxWidth + (half - a.maxWidth) * t,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: side),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Flexible(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: cover,
                                      maxHeight: cover,
                                    ),
                                    child: AspectRatio(
                                      aspectRatio: 1,
                                      child: _cover(cover, pause: .9),
                                    ),
                                  ),
                                ),
                                SizedBox(height: widget.tv ? 16 : 26),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 820,
                                  ),
                                  child: _words(
                                    _title(centred: true, size: titleSize),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_panel != null)
                          Positioned(
                            left: half,
                            right: side,
                            top: widget.tv ? 8 : 0,
                            bottom: 0,
                            child: Transform.translate(
                              offset: Offset(36 * (1 - open), 0),
                              child: _panelBox(t),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: side),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.tv ? 1720 : 1160,
                    ),
                    child: Column(
                      children: [
                        SizedBox(height: widget.tv ? 4 : 14),
                        _words(widget.line),
                        SizedBox(height: widget.tv ? 2 : 6),
                        _bar(
                          layout,
                          leading: widget.modes(layout),
                          trailing: widget.tools(layout),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: widget.tv ? c.maxHeight * .045 : 24),
            ],
          ),
        ),
      );
    },
  );
}

/// The line of time of a [PlayingStage]: the scrubber of the video player
/// with the keys of a remote and a voice for screen readers.
class PlayingLine extends StatefulWidget {
  const PlayingLine({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    required this.label,
    this.step = const Duration(seconds: 10),
    this.scale = 1,
  });

  final Duration position;
  final Duration duration;
  final ValueChanged<Duration> onSeek;
  final String label;

  /// One press of Left or Right.
  final Duration step;
  final double scale;

  @override
  State<PlayingLine> createState() => _PlayingLineState();
}

class _PlayingLineState extends State<PlayingLine> {
  final _focus = FocusNode(debugLabel: 'PlayingLine');
  bool _has = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _by(int steps) {
    if (widget.duration <= Duration.zero) return;
    final to = widget.position + widget.step * steps;
    widget.onSeek(
      to < Duration.zero
          ? Duration.zero
          : to > widget.duration
          ? widget.duration
          : to,
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || !_focus.hasFocus) return KeyEventResult.ignored;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _by(ltr ? 1 : -1);
    } else if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _by(ltr ? -1 : 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final at = formatDuration(widget.position);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      onFocusChange: (v) => setState(() => _has = v),
      child: Semantics(
        container: true,
        slider: true,
        focusable: true,
        focused: _has,
        label: widget.label,
        value: '$at / ${formatDuration(widget.duration)}',
        increasedValue: formatDuration(widget.position + widget.step),
        decreasedValue: formatDuration(
          widget.position > widget.step
              ? widget.position - widget.step
              : Duration.zero,
        ),
        onIncrease: () => _by(1),
        onDecrease: () => _by(-1),
        child: ExcludeSemantics(
          child: Scrubber(
            position: widget.position,
            duration: widget.duration,
            onSeek: widget.onSeek,
            focusNode: _focus,
            inline: true,
            scale: widget.scale,
          ),
        ),
      ),
    );
  }
}

/// A quiet word on a [PlayingStage] or its bar that opens something: the
/// speed of a book, its sleep timer.
class StageWord extends StatelessWidget {
  const StageWord({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.active = false,
    this.scale = 1,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool active;
  final double scale;

  @override
  Widget build(BuildContext context) => _StagePill(
    onPressed: onPressed,
    active: active,
    label: label,
    builder: (fg) => Padding(
      padding: EdgeInsets.symmetric(horizontal: 14 * scale),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20 * scale, color: fg),
          SizedBox(width: 8 * scale),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 14 * scale,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    ),
    height: 44 * scale,
  );
}

/// One of a few words of which one is chosen: Queue and History.
class StageTab extends StatelessWidget {
  const StageTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => _StagePill(
    onPressed: onPressed,
    active: selected,
    selected: selected,
    label: label,
    height: 36,
    builder: (fg) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

class _StagePill extends StatefulWidget {
  const _StagePill({
    required this.builder,
    required this.onPressed,
    required this.label,
    required this.height,
    this.active = false,
    this.selected,
  });

  final Widget Function(Color foreground) builder;
  final VoidCallback onPressed;
  final String label;
  final double height;
  final bool active;
  final bool? selected;

  @override
  State<_StagePill> createState() => _StagePillState();
}

class _StagePillState extends State<_StagePill> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = _focused ? PaTokens.focusLabel : PaTokens.text;
    final motion = PaMotion.of(context);
    return Semantics(
      button: true,
      focusable: true,
      focused: _focused,
      selected: widget.selected,
      label: widget.label,
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onFocusChange: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: Padding(
            // 48 to touch, whatever is drawn.
            padding: EdgeInsets.symmetric(
              vertical: math.max(0, (48 - widget.height) / 2),
            ),
            child: AnimatedContainer(
              duration: motion.duration(const Duration(milliseconds: 150)),
              constraints: BoxConstraints(minHeight: widget.height),
              decoration: BoxDecoration(
                color: _focused
                    ? PaTokens.focusRing
                    : PaTokens.text.withValues(
                        alpha: widget.active
                            ? .18
                            : _hovered
                            ? .12
                            : 0,
                      ),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: widget.builder(fg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
