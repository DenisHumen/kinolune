// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralEdge;
import 'package:pa_haptics/pa_haptics.dart';

import '../l10n/pa_player_strings.dart';
import '../trickplay.dart';
import '../video/osd_model.dart';
import 'tokens.dart';

/// Thin progress bar that grows on hover/focus/drag. Tap or drag to seek.
/// Keyboard/D-pad seeking is handled by the owning screen while this is
/// focused (left/right ±10 s).
///
/// With [trickplay] (PLAY-009), dragging or hovering shows the preview of
/// the position under the pointer above the bar.
///
/// With [chapters] (UI-013), the bar carries a tick at the start of each
/// chapter and the preview names the chapter under the pointer.
class Scrubber extends StatefulWidget {
  const Scrubber({
    super.key,
    required this.position,
    required this.duration,
    this.buffer = Duration.zero,
    required this.onSeek,
    this.onDragging,
    this.focusNode,
    this.height = 6,
    this.showTimes = true,
    this.endLabel,
    this.trickplay,
    this.chapters = const [],
    this.chapterName,
    this.inline = false,
    this.scale = 1,
    this.previewBottom,
    this.showFocus = true,
    this.step = const Duration(seconds: 10),
  });

  final Duration position;
  final Duration duration;
  final Duration buffer;
  final ValueChanged<Duration> onSeek;

  /// The line is held (true) and let go (false).
  final ValueChanged<bool>? onDragging;
  final FocusNode? focusNode;

  /// How far one swipe of a screen reader goes (BUG-442).
  final Duration step;

  /// Whether the focus is drawn: not while the mouse or a finger leads
  /// (DSN-053), the line has the focus then only for the arrow keys.
  final bool showFocus;
  final double height;
  final bool showTimes;

  /// Overrides the right-hand label (default: "-remaining").
  final String? endLabel;

  /// Seek previews of the file; null: none.
  final TrickplaySource? trickplay;

  /// Chapter markers, sorted by start.
  final List<PlaybackChapter> chapters;

  /// The player bar (DSN-047): the times stand left and right of the line,
  /// the playhead is always a pill, and chapters part the line into pieces.
  final bool inline;

  /// Size of the inline bar: a TV is read from the sofa.
  final double scale;

  /// How far above the line's bottom the preview stands. The player bar has
  /// buttons over the line, and the preview clears them (BUG-293).
  final double? previewBottom;

  /// Name of chapter `i` for the preview; default: its title.
  final String Function(int index)? chapterName;

  @override
  State<Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<Scrubber> {
  double? _drag; // 0..1 while dragging
  double? _hover; // 0..1 while the mouse is over the bar
  bool _hasFocus = false;
  bool get _focused => _hasFocus && widget.showFocus;
  bool _hovered = false;
  TrickplayLoader? _loader;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(Scrubber old) {
    super.didUpdateWidget(old);
    if (!identical(old.trickplay, widget.trickplay)) {
      _loader?.dispose();
      _loader = null;
      _attach();
    }
  }

  @override
  void dispose() {
    if (_drag != null) widget.onDragging?.call(false);
    _loader?.dispose();
    super.dispose();
  }

  void _attach() {
    final source = widget.trickplay;
    if (source != null) _loader = TrickplayLoader(source);
  }

  /// The position under the pointer, while dragging or hovering.
  double? get _pointer => _drag ?? _hover;

  void _preview() {
    final f = _pointer;
    if (f != null && widget.duration > Duration.zero) {
      _loader?.request(_at(f));
    }
  }

  double get _fraction {
    final d = widget.duration.inMilliseconds;
    if (d <= 0) return 0;
    return (widget.position.inMilliseconds / d).clamp(0.0, 1.0);
  }

  double get _bufferFraction {
    final d = widget.duration.inMilliseconds;
    if (d <= 0) return 0;
    return (widget.buffer.inMilliseconds / d).clamp(0.0, 1.0);
  }

  Duration _at(double f) => Duration(
    milliseconds: (widget.duration.inMilliseconds * f.clamp(0.0, 1.0)).round(),
  );

  /// One [Scrubber.step] on or back, inside the video.
  Duration _stepped(int by) {
    final to = widget.position + widget.step * by;
    if (to < Duration.zero) return Duration.zero;
    return to > widget.duration ? widget.duration : to;
  }

  void _update(Offset local, double width) {
    final from = _drag;
    final to = (local.dx / width).clamp(0.0, 1.0);
    setState(() => _drag = to);
    _hapticBetween(from, to);
    _preview();
  }

  /// Ends the drag; where it was, null if there was none.
  double? _letGo() {
    final held = _drag;
    if (held == null) return null;
    setState(() => _drag = null);
    widget.onDragging?.call(false);
    return held;
  }

  /// Felt steps of the bar while dragging (UI-062): every 1/20 of it.
  static const _hapticSteps = 20;

  /// UI-062: a chapter start passed while dragging is a firm click, any
  /// other step a light tick.
  void _hapticBetween(double? from, double to) {
    final total = widget.duration.inMilliseconds;
    if (from == null || total <= 0 || from == to) return;
    final lo = from < to ? from : to, hi = from < to ? to : from;
    for (final c in widget.chapters) {
      final at = c.start.inMilliseconds / total;
      if (at > 0 && at > lo && at <= hi) {
        Haptics.play(HapticEvent.scrubChapter);
        return;
      }
    }
    if ((from * _hapticSteps).floor() != (to * _hapticSteps).floor()) {
      Haptics.play(HapticEvent.scrubTick);
    }
  }

  /// The preview bubble has something to show: a picture or a chapter.
  bool get _previews => _loader != null || widget.chapters.isNotEmpty;

  /// "12:34 · Chapter title" for the preview at [at].
  String _bubbleLabel(Duration at) {
    final time = formatDuration(at);
    final i = chapterIndexAt(widget.chapters, at);
    if (i < 0) return time;
    final name = widget.chapterName?.call(i) ?? widget.chapters[i].title;
    return name == null || name.isEmpty ? time : '$time · $name';
  }

  void _hoverAt(Offset local, double width) {
    if (!_previews) return;
    setState(() => _hover = (local.dx / width).clamp(0.0, 1.0));
    _preview();
  }

  @override
  Widget build(BuildContext context) {
    final f = _drag ?? _fraction;
    final active = _focused || _hovered || _drag != null;
    final shown = _drag != null ? _at(_drag!) : widget.position;
    final left = widget.duration - shown;
    final remaining = left.isNegative ? Duration.zero : left;
    // Reduce Motion zeroes these durations.
    final motion = PaMotion.of(context);
    final bar = LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final h = widget.inline
            ? widget.height * widget.scale
            : active
            ? widget.height * 1.6
            : widget.height;
        final gesture = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            widget.onSeek(_at(d.localPosition.dx / w));
          },
          onHorizontalDragStart: (d) {
            _update(d.localPosition, w);
            widget.onDragging?.call(true);
          },
          onHorizontalDragUpdate: (d) => _update(d.localPosition, w),
          onHorizontalDragEnd: (_) {
            final v = _letGo();
            if (v != null) widget.onSeek(_at(v));
          },
          onHorizontalDragCancel: _letGo,
          child: SizedBox(
            // UI-021: the inline bar is as tall as a finger needs.
            height: widget.inline ? 48 : 28,
            child: Center(
              child: AnimatedContainer(
                duration: motion.instant,
                curve: motion.standard,
                width: w,
                height: h,
                decoration: BoxDecoration(
                  color: PaTokens.track,
                  borderRadius: BorderRadius.circular(h),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: _bufferFraction,
                      child: Container(
                        decoration: BoxDecoration(
                          color: PaTokens.text.withValues(alpha: .22),
                          borderRadius: BorderRadius.circular(h),
                        ),
                      ),
                    ),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: f,
                      child: Container(
                        // DSN-030: what was watched in the accent.
                        decoration: BoxDecoration(
                          color: widget.inline
                              ? PaTokens.text
                              : PaTokens.accent,
                          borderRadius: BorderRadius.circular(h),
                        ),
                      ),
                    ),
                    if (widget.duration > Duration.zero)
                      for (final c in widget.chapters)
                        if (c.start > Duration.zero &&
                            c.start < widget.duration)
                          Positioned(
                            key: ValueKey(
                              'chapter-marker-${c.start.inMilliseconds}',
                            ),
                            left:
                                w *
                                    c.start.inMilliseconds /
                                    widget.duration.inMilliseconds -
                                1.5,
                            top: 0,
                            bottom: 0,
                            width: 3,
                            child: ColoredBox(
                              color: widget.inline
                                  ? PaTokens.sunken
                                  : PaTokens.chapterMark,
                            ),
                          ),
                  ],
                ),
              ),
            ),
          ),
        );
        // DSN-030: a knob at the playhead while the bar is focused,
        // hovered or dragged — the clear «you are here» of the remote.
        // DSN-047: in the player bar it is a pill and always there.
        final knob = _focused ? 22.0 : (active ? 18.0 : 0.0);
        const round = 22.0;
        // DSN-053: while it is held, pointed at or focused, the pill turns
        // into a small lens over the line, as sliders of glass do.
        final knobWidth = widget.inline ? 34.0 * widget.scale : round;
        final knobHeight = widget.inline ? 22.0 * widget.scale : round;
        final knobScale = widget.inline ? (active ? 1.0 : .56) : knob / round;
        final lens = widget.inline && active;
        // On the end of what was played (BUG-442). The pill stays on the
        // line, as wide as it is drawn; the round knob may stand half over.
        final inside = widget.inline ? knobWidth * knobScale / 2 : 0.0;
        final left =
            (w * f).clamp(inside, w > inside * 2 ? w - inside : inside) -
            knobWidth / 2;
        // A box of the largest size stays centred on the playhead; only
        // the scale animates, so the knob grows from its centre.
        final knobbed = Stack(
          clipBehavior: Clip.none,
          children: [
            gesture,
            Positioned(
              left: left,
              top: (widget.inline ? 24 : 14) - knobHeight / 2,
              width: knobWidth,
              height: knobHeight,
              child: IgnorePointer(
                child: AnimatedScale(
                  key: const ValueKey('scrubber-knob'),
                  scale: knobScale,
                  duration: motion.instant,
                  curve: motion.standard,
                  child: PaSpectralEdge(
                    radius: knobHeight / 2,
                    light: _focused ? PaEdgeLight.focus : PaEdgeLight.lit,
                    visible: lens,
                    child: AnimatedContainer(
                      duration: motion.instant,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: lens ? PaTokens.sunken : PaTokens.text,
                        borderRadius: BorderRadius.circular(knobHeight),
                        // The remote's focus: a ring in the accent.
                        border: _focused && !widget.inline
                            ? Border.all(color: PaTokens.accent, width: 3)
                            : null,
                        boxShadow: [
                          BoxShadow(color: PaTokens.shadow, blurRadius: 6),
                        ],
                      ),
                      child: lens
                          ? _MagnifiedLine(height: h * 1.7)
                          : const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
        final loader = _loader;
        final pointer = _pointer;
        final barRegion = MouseRegion(
          onHover: (e) => _hoverAt(e.localPosition, w),
          onExit: (_) => setState(() => _hover = null),
          child: knobbed,
        );
        // Always a Stack: switching the tree would restart a drag.
        return Stack(
          clipBehavior: Clip.none,
          children: [
            barRegion,
            if (_previews && pointer != null)
              Positioned(
                bottom: widget.previewBottom ?? 32,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: _TrickplayBubble(
                    loader: loader,
                    fraction: pointer,
                    barWidth: w,
                    label: _bubbleLabel(_at(pointer)),
                  ),
                ),
              ),
          ],
        );
      },
    );
    final known = widget.duration > Duration.zero;
    return Semantics(
      container: true,
      slider: true,
      label: PaPlayerStrings.of(context).infoPosition,
      value: '${formatDuration(shown)} / ${formatDuration(widget.duration)}',
      increasedValue: known ? formatDuration(_stepped(1)) : null,
      decreasedValue: known ? formatDuration(_stepped(-1)) : null,
      onIncrease: known ? () => widget.onSeek(_stepped(1)) : null,
      onDecrease: known ? () => widget.onSeek(_stepped(-1)) : null,
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (v) => setState(() => _hasFocus = v),
        child: ExcludeSemantics(
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: widget.inline
                ? _inlineRow(bar, shown, remaining)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      bar,
                      if (widget.showTimes)
                        Row(
                          children: [
                            Text(
                              formatDuration(shown),
                              style: _timeStyle.copyWith(color: PaTokens.text),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                widget.endLabel ??
                                    '-${formatDuration(remaining)}',
                                textAlign: TextAlign.end,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: _timeStyle,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  /// «46:29 ——— −7:39»: both labels as wide as the longest one, so the line
  /// does not move when a digit changes.
  Widget _inlineRow(Widget bar, Duration shown, Duration remaining) {
    final style = _timeStyle.copyWith(
      color: PaTokens.text,
      fontSize: 14 * widget.scale,
      fontWeight: FontWeight.w600,
    );
    final total = formatDuration(widget.duration);
    final widest = total.replaceAll(RegExp(r'\d'), '0');
    Widget time(String text, TextAlign align) => Stack(
      alignment: align == TextAlign.start
          ? AlignmentDirectional.centerStart
          : AlignmentDirectional.centerEnd,
      children: [
        ExcludeSemantics(
          child: Opacity(opacity: 0, child: Text('-$widest', style: style)),
        ),
        Text(text, style: style, textAlign: align),
      ],
    );
    return Row(
      children: [
        time(formatDuration(shown), TextAlign.start),
        SizedBox(width: 14 * widget.scale),
        Expanded(child: bar),
        SizedBox(width: 14 * widget.scale),
        time(
          widget.duration > Duration.zero
              ? '-${formatDuration(remaining)}'
              : '',
          TextAlign.end,
        ),
      ],
    );
  }
}

/// The line under the lens of the playhead, larger: played before the
/// middle, still to come after it.
class _MagnifiedLine extends StatelessWidget {
  const _MagnifiedLine({required this.height});

  final double height;

  @override
  Widget build(BuildContext context) => Center(
    child: SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: ColoredBox(color: PaTokens.text)),
          Expanded(child: ColoredBox(color: PaTokens.track)),
        ],
      ),
    ),
  );
}

/// The preview above the bar at [fraction] of its width, kept inside it.
class _TrickplayBubble extends StatelessWidget {
  const _TrickplayBubble({
    required this.loader,
    required this.fraction,
    required this.barWidth,
    required this.label,
  });

  final TrickplayLoader? loader;
  final double fraction;
  final double barWidth;
  final String label;

  @override
  Widget build(BuildContext context) {
    final width = (barWidth * 0.28).clamp(160.0, 240.0);
    final loader = this.loader;
    return ListenableBuilder(
      listenable: loader ?? const _NoListenable(),
      builder: (context, _) {
        final frame = loader?.frame;
        final image = loader?.image;
        final crop = frame?.crop;
        final aspect = crop != null && crop.height > 0
            ? crop.width / crop.height
            : image != null && image.height > 0
            ? image.width / image.height
            : 16 / 9;
        final left = (barWidth * fraction - width / 2).clamp(
          0.0,
          (barWidth - width).clamp(0.0, double.infinity),
        );
        return Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.only(left: left),
            child: Column(
              key: const ValueKey('trickplay-preview'),
              mainAxisSize: MainAxisSize.min,
              children: [
                if (frame != null && image != null)
                  Container(
                    width: width,
                    height: width / aspect,
                    decoration: BoxDecoration(
                      border: Border.all(color: PaTokens.text, width: 1.5),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: TrickplayImage(image: image, frame: frame),
                  ),
                const SizedBox(height: 4),
                // On a plate of its own: the picture under it can be white.
                SizedBox(
                  width: width,
                  child: Center(
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: PaTokens.sunken.withValues(alpha: .8),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Text(
                          label,
                          key: const ValueKey('scrubber-preview-label'),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _timeStyle.copyWith(color: PaTokens.text),
                        ),
                      ),
                    ),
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

/// A listenable that never fires (a bubble without trickplay).
class _NoListenable implements Listenable {
  const _NoListenable();

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

TextStyle get _timeStyle => TextStyle(
  color: PaTokens.textSecondary,
  fontSize: 14,
  fontFeatures: [FontFeature.tabularFigures()],
);
