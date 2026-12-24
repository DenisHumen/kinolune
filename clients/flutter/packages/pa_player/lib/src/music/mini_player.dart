// SPDX-License-Identifier: MPL-2.0
//
// The mini player (DSN-054): one design in three sizes, for music and for
// audiobooks. A capsule of smoked glass, warmed from its start by the light
// of the cover; the cover is round, as a record, and what was heard goes
// round its edge. The page of what is playing grows out of it.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassSettings, PaMotion, PaPerformanceProfile;

import '../l10n/pa_player_strings.dart';
import '../ui/focus_button.dart';
import '../ui/tokens.dart';
import 'artwork.dart';

/// Paints the background of the mini player under [child], clipped to
/// [radius] ([MiniPlayer.surface]).
typedef MiniPlayerSurface = Widget Function(Widget child, BorderRadius radius);

/// Opens the page of what is playing; it may grow out of the [cover] and the
/// [body] of the mini player.
typedef MiniPlayerOpen = void Function(BuildContext cover, BuildContext body);

/// How the mini player looks (MUS-005, research 01 §4.11).
enum MiniPlayerStyle {
  /// Phone: a capsule floating above the tab bar.
  capsule,

  /// Desktop and tablet: a wider capsule along the bottom with the transport,
  /// the line of time and the format.
  bar,

  /// TV: the remote focuses the capsule, OK opens the page.
  tv,
}

class MiniPlayer extends StatefulWidget {
  const MiniPlayer({
    super.key,
    required this.style,
    required this.barKey,
    required this.cover,
    required this.title,
    required this.progress,
    required this.playing,
    required this.play,
    required this.openLabel,
    required this.onOpen,
    required this.onPlay,
    this.onNext,
    this.coverUri,
    this.coverColour,
    this.subtitle,
    this.before = const [],
    this.after = const [],
    this.line,
    this.note,
    this.noteKey,
    this.closeLabel,
    this.onClose,
    this.surface,
  });

  final MiniPlayerStyle style;

  /// Key of what opens the page.
  final Key barKey;

  /// The square picture, and the light of it.
  final Widget cover;
  final String? coverUri;
  final Color? coverColour;

  final String title;
  final String? subtitle;

  /// Heard, 0..1.
  final double progress;
  final bool playing;

  /// The play button with what stands before and after it.
  final Widget play;
  final List<Widget> before, after;

  /// The line of time and a short fact, where there is room (a computer).
  final Widget? line;
  final String? note;
  final Key? noteKey;

  final String openLabel;
  final MiniPlayerOpen onOpen;

  /// The media keys of a remote.
  final VoidCallback onPlay;
  final VoidCallback? onNext;

  /// Stops and hides (BUG-071): a swipe down or aside on a phone, «×» on the
  /// others. Null: it cannot be closed.
  final String? closeLabel;
  final VoidCallback? onClose;

  final MiniPlayerSurface? surface;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  final _cover = GlobalKey(), _body = GlobalKey();
  bool _focused = false;

  void _open() {
    final cover = _cover.currentContext, body = _body.currentContext;
    if (cover != null && body != null) widget.onOpen(cover, body);
  }

  @override
  Widget build(BuildContext context) => switch (widget.style) {
    MiniPlayerStyle.capsule => _capsule(context),
    MiniPlayerStyle.bar => _bar(context),
    MiniPlayerStyle.tv => _tv(context),
  };

  // ------------------------------------------------------------------ parts

  /// The capsule: the surface, the warmth of the cover on it, then [child].
  Widget _shell({
    required Key key,
    required double height,
    required Widget child,
  }) {
    final radius = BorderRadius.circular(height / 2);
    final body = CoverColour(
      uri: widget.coverUri,
      drawn: widget.coverColour ?? const Color(0x00000000),
      builder: (context, colour) => TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: colour),
        duration: PaMotion.of(
          context,
        ).duration(const Duration(milliseconds: 600)),
        child: child,
        builder: (context, c, child) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: AlignmentDirectional.centerStart,
              end: AlignmentDirectional.centerEnd,
              colors: [
                for (final a in const [.3, .17, .05, .0])
                  (c ?? colour).withValues(alpha: a * (c ?? colour).a),
              ],
              stops: const [0, .3, .68, 1],
            ),
          ),
          child: child,
        ),
      ),
    );
    final surface = widget.surface;
    return ClipRRect(
      key: key,
      borderRadius: radius,
      child: SizedBox(
        key: _body,
        height: height,
        child: surface == null
            ? ColoredBox(color: PaTokens.surface, child: body)
            : surface(body, radius),
      ),
    );
  }

  /// The cover as a record; what was heard runs round it.
  Widget _record(double size, {bool dark = false}) => CustomPaint(
    painter: _HeardPainter(
      progress: widget.progress,
      track: dark
          ? PaTokens.focusLabel.withValues(alpha: .2)
          : PaTokens.text.withValues(alpha: .2),
      heard: dark ? PaTokens.focusLabel : PaTokens.text,
    ),
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: SizedBox.square(
        key: _cover,
        dimension: size - 8,
        child: ClipOval(child: widget.cover),
      ),
    ),
  );

  Widget _words({Color? colour, Color? second}) {
    final fg = colour ?? PaTokens.text;
    // The mini player keeps its height: its lines grow up to 1.3x with the
    // system text size, the full size is on its page (QA-009).
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.title,
            key: const ValueKey('bar-title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontSize: 15,
              height: 1.25,
              fontWeight: FontWeight.w600,
              letterSpacing: -.2,
            ),
          ),
          if (widget.subtitle case final s? when s.isNotEmpty)
            Text(
              s,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: second ?? fg.withValues(alpha: .76),
                fontSize: 13,
                height: 1.25,
              ),
            ),
        ],
      ),
    );
  }

  Widget _close(double size) => widget.onClose == null
      ? const SizedBox.shrink()
      : FocusIconButton(
          key: const ValueKey('bar-close'),
          icon: Icons.close_rounded,
          tooltip: widget.closeLabel ?? PaPlayerStrings.of(context).close,
          size: size,
          iconSize: size * .5,
          onPressed: widget.onClose,
        );

  Widget _tappable(Widget child) => _Tappable(
    key: widget.barKey,
    label: widget.openLabel,
    onTap: _open,
    child: child,
  );

  // ------------------------------------------------------------------ phone

  /// A fling faster than this (logical px/s) closes or opens (BUG-071).
  static const _fling = 300.0;

  Widget _capsule(BuildContext context) => GestureDetector(
    key: const ValueKey('mini-player-swipe'),
    onVerticalDragEnd: (d) {
      final v = d.primaryVelocity ?? 0;
      if (v >= _fling) widget.onClose?.call();
      // Up: the page comes after the finger.
      if (v <= -_fling) _open();
    },
    onHorizontalDragEnd: widget.onClose == null
        ? null
        : (d) {
            if ((d.primaryVelocity ?? 0).abs() >= _fling) widget.onClose!();
          },
    child: _shell(
      key: const ValueKey('mini-player-capsule'),
      height: 64,
      child: _tappable(
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 10, 0),
          child: Row(
            children: [
              _record(52),
              const SizedBox(width: 12),
              Expanded(child: _words()),
              ...widget.before,
              widget.play,
              ...widget.after,
            ],
          ),
        ),
      ),
    ),
  );

  // --------------------------------------------------------------- computer

  Widget _bar(BuildContext context) => _shell(
    key: const ValueKey('mini-player-bar'),
    height: 72,
    child: _tappable(
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
        child: LayoutBuilder(
          builder: (context, c) {
            final roomy = c.maxWidth >= 720;
            final line = widget.line, note = widget.note;
            return Row(
              children: [
                _record(56),
                const SizedBox(width: 14),
                if (roomy && line != null)
                  SizedBox(width: c.maxWidth * .22, child: _words())
                else
                  Expanded(child: _words()),
                const SizedBox(width: 12),
                ...widget.before,
                widget.play,
                ...widget.after,
                if (roomy && line != null) ...[
                  const SizedBox(width: 16),
                  Expanded(child: line),
                  if (note != null && c.maxWidth >= 900) ...[
                    const SizedBox(width: 18),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 170),
                      child: Text(
                        note,
                        key: widget.noteKey,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          color: PaTokens.text.withValues(alpha: .76),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ],
                const SizedBox(width: 10),
                FocusIconButton(
                  key: const ValueKey('bar-open'),
                  icon: Icons.keyboard_arrow_up_rounded,
                  tooltip: widget.openLabel,
                  size: 40,
                  onPressed: _open,
                ),
                _close(40),
              ],
            );
          },
        ),
      ),
    ),
  );

  // --------------------------------------------------------------------- TV

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.mediaPlayPause ||
        k == LogicalKeyboardKey.mediaPlay ||
        k == LogicalKeyboardKey.mediaPause) {
      widget.onPlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackNext && widget.onNext != null) {
      widget.onNext!();
      return KeyEventResult.handled;
    }
    // OK on the remote (DPAD_CENTER), whatever shortcuts the app has.
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA) {
      _open();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The remote focuses the capsule itself; «×» stands beside it: D-pad
  /// right reaches it (BUG-071).
  Widget _tv(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Focus(
          onKeyEvent: _onKey,
          skipTraversal: true,
          child: FocusableActionDetector(
            key: widget.barKey,
            onFocusChange: (f) => setState(() => _focused = f),
            mouseCursor: SystemMouseCursors.click,
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  _open();
                  return null;
                },
              ),
            },
            child: Semantics(
              button: true,
              label: widget.openLabel,
              child: GestureDetector(
                onTap: _open,
                child: AnimatedScale(
                  scale: _focused ? PaMotion.of(context).scale(1.05) : 1.0,
                  duration: const Duration(milliseconds: 150),
                  child: _shell(
                    key: const ValueKey('mini-player-plate'),
                    height: 64,
                    child: AnimatedContainer(
                      key: const ValueKey('mini-player-tv'),
                      duration: const Duration(milliseconds: 150),
                      padding: const EdgeInsets.fromLTRB(6, 0, 20, 0),
                      decoration: BoxDecoration(
                        color: _focused
                            ? PaTokens.focusRing
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(32),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _record(52, dark: _focused),
                          const SizedBox(width: 12),
                          Flexible(
                            child: _words(
                              colour: _focused ? PaTokens.focusLabel : null,
                            ),
                          ),
                          const SizedBox(width: 14),
                          PlayingLevel(
                            key: const ValueKey('tv-state'),
                            playing: widget.playing,
                            size: 18,
                            color: _focused
                                ? PaTokens.focusLabel
                                : PaTokens.text,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      // It stands over the page, not on the capsule: a dark disc of its own,
      // without a second blur.
      if (widget.onClose != null) ...[
        const SizedBox(width: 8),
        DecoratedBox(
          key: const ValueKey('bar-close-disc'),
          decoration: BoxDecoration(
            color: PaTokens.sunken.withValues(alpha: .78),
            shape: BoxShape.circle,
          ),
          child: _close(44),
        ),
      ],
    ],
  );
}

/// The capsule opens the page; under the pointer and the focus of a
/// keyboard it is a little lighter.
class _Tappable extends StatefulWidget {
  const _Tappable({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_Tappable> createState() => _TappableState();
}

class _TappableState extends State<_Tappable> {
  bool _lit = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    onTap: widget.onTap,
    explicitChildNodes: true,
    child: FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (v) => setState(() => _lit = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: widget.onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              width: 2,
              color: PaTokens.text.withValues(alpha: _lit ? .9 : 0),
            ),
          ),
          child: widget.child,
        ),
      ),
    ),
  );
}

/// Three small columns that move while something plays and lie low on pause
/// (DSN-054): the track of a list, the capsule of a TV. With Reduce Motion
/// and on a weak device they stand.
///
/// Every frame of theirs also draws the glass over the page anew, so they
/// follow the rule of the light of a page: a slow timer instead of the frames
/// of the display, and only while the page is in sight.
class PlayingLevel extends StatefulWidget {
  const PlayingLevel({
    super.key,
    required this.playing,
    required this.color,
    this.size = 16,
  });

  final bool playing;
  final Color color;
  final double size;

  /// How often the columns are drawn while they move.
  static const frameInterval = Duration(milliseconds: 100);

  /// One turn of their dance.
  static const period = Duration(milliseconds: 4800);

  @override
  State<PlayingLevel> createState() => PlayingLevelState();
}

/// State of a [PlayingLevel]; [moving] tells whether the columns move.
class PlayingLevelState extends State<PlayingLevel> {
  final _t = ValueNotifier<double>(0);
  Timer? _tick;

  bool get moving => _tick != null;

  void _run() {
    final move =
        widget.playing &&
        TickerMode.valuesOf(context).enabled &&
        !PaMotion.of(context).reduceMotion &&
        PaGlassSettings.maybeOf(context)?.performance !=
            PaPerformanceProfile.reduced;
    if (move == moving) return;
    _tick?.cancel();
    _tick = !move
        ? null
        : Timer.periodic(PlayingLevel.frameInterval, (_) {
            _t.value =
                (_t.value +
                    PlayingLevel.frameInterval.inMicroseconds /
                        PlayingLevel.period.inMicroseconds) %
                1;
          });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(PlayingLevel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _run();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size.square(widget.size),
      painter: _LevelPainter(_t, widget.color, widget.playing),
    ),
  );
}

class _LevelPainter extends CustomPainter {
  _LevelPainter(this.t, this.color, this.playing) : super(repaint: t);

  final ValueListenable<double> t;
  final Color color;
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / 5;
    final paint = Paint()..color = color;
    for (var i = 0; i < 3; i++) {
      // Whole numbers of waves a turn: the loop has no seam.
      final a = 2 * math.pi * t.value;
      final wave =
          .5 +
          .28 * math.sin(a * (3 + i) + i * 1.9 + .8) +
          .22 * math.sin(a * (5 - i) + i * 2.7);
      final h = size.height * (playing ? .24 + .7 * wave : .22);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * 2 * w, size.height - h, w, h),
          Radius.circular(w / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) =>
      old.color != color || old.playing != playing;
}

/// A thin circle and the heard part of it, clockwise from the top.
class _HeardPainter extends CustomPainter {
  const _HeardPainter({
    required this.progress,
    required this.track,
    required this.heard,
  });

  final double progress;
  final Color track, heard;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawOval(rect, paint..color = track);
    if (progress <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * progress.clamp(0.0, 1.0),
      false,
      paint..color = heard,
    );
  }

  @override
  bool shouldRepaint(_HeardPainter old) =>
      old.progress != progress || old.track != track || old.heard != heard;
}
