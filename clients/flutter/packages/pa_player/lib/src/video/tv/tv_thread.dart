// SPDX-License-Identifier: MPL-2.0
//
// The thread (DSN-068, docs/design/tv-mode.md 10.5): how a remote looks for a
// place in a film. A short press jumps ten seconds and the film goes on, only
// the line is seen. A held arrow pauses the film and a strip of five pictures
// runs, faster and faster; the engine is told once, at the end.
//
// It takes everything it needs from outside, so it lives in the second engine
// of a TV box too.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../trickplay.dart';
import '../../ui/tokens.dart';
import '../osd_model.dart';

enum TvThreadPhase {
  /// Only the film.
  hidden,

  /// The line and the time, after a short press.
  jump,

  /// The strip: the arrow is held, or was and the person looks.
  strip,
}

/// Where the remote is in the film. It moves nothing by itself: [seek],
/// [pause] and [resume] do.
class TvThread extends ChangeNotifier {
  TvThread({
    required this.position,
    required this.duration,
    required this.playing,
    required this.seek,
    required this.pause,
    required this.resume,
    this.chapters = const [],
    this.step = const Duration(seconds: 10),
  });

  final Duration Function() position;
  final Duration Function() duration;
  final bool Function() playing;
  final void Function(Duration to) seek;
  final VoidCallback pause;
  final VoidCallback resume;

  /// Of the film that plays now.
  List<PlaybackChapter> chapters;

  /// Of a short press.
  final Duration step;

  /// An arrow is held from here on.
  static const holdAfter = Duration(milliseconds: 400);

  /// The line of a short press goes away.
  static const jumpFor = Duration(milliseconds: 1500);

  /// The film goes on from the chosen place without «OK».
  static const goOnAfter = Duration(seconds: 4);

  static const _tick = Duration(milliseconds: 140);

  /// A chapter holds the strip for a moment.
  static const _chapterTicks = 3;

  TvThreadPhase get phase => _phase;
  TvThreadPhase _phase = TvThreadPhase.hidden;

  /// The chosen place.
  Duration get at => _at;
  Duration _at = Duration.zero;

  /// Between two pictures of the strip.
  Duration get stride => _stride;
  Duration _stride = const Duration(seconds: 10);

  /// The arrow is down: -1, 1; 0 when it is not.
  int _way = 0;
  int _ticks = 0, _rest = 0;
  bool _played = false;
  Timer? _hold, _run, _end;

  bool get open => _phase == TvThreadPhase.strip;

  /// The film plays, or will in a moment, after the strip.
  bool get goesOn => _goesOn;
  bool _goesOn = false;

  @override
  void dispose() {
    _stopTimers();
    super.dispose();
  }

  void _stopTimers() {
    _hold?.cancel();
    _run?.cancel();
    _end?.cancel();
  }

  /// The arrow went down.
  void down(int way) {
    if (_way != 0) return;
    _way = way;
    _since
      ..reset()
      ..start();
    _end?.cancel();
    _hold?.cancel();
    _hold = Timer(holdAfter, _begin);
  }

  /// The arrow repeats. A keyboard does so by itself and [holdAfter] decides;
  /// a repeat right after the press is one message of a phone as a remote: the
  /// arrow was held.
  void again() {
    if (_way == 0 || _run != null) return;
    if (_since.elapsed >= const Duration(milliseconds: 100)) return;
    _hold?.cancel();
    _begin();
  }

  final _since = Stopwatch();

  /// Between «down» and «up» of an arrow.
  bool get pressed => _way != 0;

  /// The arrow is up again.
  void up() {
    final way = _way;
    if (way == 0) return;
    _way = 0;
    if (_hold?.isActive ?? false) {
      _hold!.cancel();
      _short(way);
      return;
    }
    _run?.cancel();
    _run = null;
    _wait();
  }

  void _short(int way) {
    if (open) {
      // Over the strip it only chooses.
      _at = _clamp(_at + step * way);
      _stride = step;
      _wait();
      notifyListeners();
      return;
    }
    // Several presses in a row count from the last one: the engine tells of a
    // new place only later.
    final from = _phase == TvThreadPhase.jump ? _at : position();
    _at = _clamp(from + step * way);
    _phase = TvThreadPhase.jump;
    seek(_at);
    _end = Timer(jumpFor, close);
    notifyListeners();
  }

  void _begin() {
    if (!open) {
      _at = _phase == TvThreadPhase.jump ? _at : position();
      _played = playing();
      if (_played) pause();
    }
    _phase = TvThreadPhase.strip;
    _ticks = 0;
    _rest = 0;
    _run = Timer.periodic(_tick, (_) => _advance());
    _advance();
  }

  /// Ten seconds at a time, after a second thirty, after three sixty.
  Duration get _pace {
    final held = _tick * _ticks;
    if (held < const Duration(seconds: 1)) return const Duration(seconds: 10);
    if (held < const Duration(seconds: 3)) return const Duration(seconds: 30);
    return const Duration(seconds: 60);
  }

  void _advance() {
    if (_rest > 0) {
      _rest--;
      return;
    }
    _stride = _pace;
    _ticks++;
    final from = _at;
    var to = _clamp(from + _stride * _way);
    for (final c in chapters) {
      final passed = _way > 0
          ? c.start > from && c.start <= to
          : c.start < from && c.start >= to;
      if (passed && c.start > Duration.zero) {
        to = c.start;
        _rest = _chapterTicks;
        break;
      }
    }
    _at = to;
    notifyListeners();
  }

  void _wait() {
    _end?.cancel();
    _end = Timer(goOnAfter, watch);
  }

  /// «OK»: the film goes on from here.
  void watch() {
    if (!open) return;
    _goesOn = true;
    _leave();
    seek(_at);
    resume();
  }

  /// «Back»: as if the arrow was never held.
  void cancel() {
    if (!open) return close();
    _goesOn = _played;
    _leave();
    if (_played) resume();
  }

  void _leave() {
    _stopTimers();
    _run = null;
    _way = 0;
    _phase = TvThreadPhase.hidden;
    notifyListeners();
  }

  /// Something else takes the screen, or the line has stood long enough.
  void close() {
    if (open) return cancel();
    if (_phase == TvThreadPhase.hidden && _way == 0) return;
    _leave();
  }

  Duration _clamp(Duration to) {
    final all = duration();
    if (to < Duration.zero) return Duration.zero;
    return all > Duration.zero && to > all ? all : to;
  }
}

double _px(double pixels) => pixels / 2;

/// The thread over the film.
class TvThreadLayer extends StatelessWidget {
  const TvThreadLayer({
    super.key,
    required this.thread,
    this.trickplay,
    this.chapterName,
  });

  final TvThread thread;
  final TrickplaySource? trickplay;

  /// Name of chapter `i`; default: its title.
  final String Function(int index)? chapterName;

  /// How much of the foot of the screen it takes: the subtitles stand over
  /// it.
  static double heightOf(TvThreadPhase phase, {required bool pictures}) =>
      switch (phase) {
        TvThreadPhase.hidden => 0,
        TvThreadPhase.jump => _px(200),
        TvThreadPhase.strip => _px(pictures ? 466 : 260),
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: thread,
    builder: (context, _) {
      final shown = thread.phase != TvThreadPhase.hidden;
      return IgnorePointer(
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: PaMotion.of(
            context,
          ).duration(const Duration(milliseconds: 160)),
          child: !shown && thread.at == Duration.zero
              ? const SizedBox.expand()
              : _face(context),
        ),
      );
    },
  );

  Widget _face(BuildContext context) {
    final strip = thread.open;
    final all = thread.duration();
    final share = all <= Duration.zero
        ? 0.0
        : (thread.at.inMilliseconds / all.inMilliseconds).clamp(0.0, 1.0);
    final i = chapterIndexAt(thread.chapters, thread.at);
    final chapter = i < 0
        ? null
        : chapterName?.call(i) ?? thread.chapters[i].title;
    final time = TextStyle(
      fontSize: _px(38),
      height: 1.2,
      fontWeight: FontWeight.w700,
      color: PaTokens.text,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return DecoratedBox(
      key: const ValueKey('tv-thread'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [
            Color(0x00000000),
            Color(0x00000000),
            Color(0xD9000000),
          ],
          stops: [0, strip ? .45 : .7, 1],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final margin = _px(160);
          final line = box.maxWidth - 2 * margin;
          return Stack(
            children: [
              if (strip && trickplay != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: _px(208),
                  height: _px(234),
                  child: Center(
                    child: _Strip(
                      thread: thread,
                      source: trickplay!,
                      wide: box.maxWidth,
                    ),
                  ),
                ),
              Positioned(
                left: margin,
                right: margin,
                bottom: _px(142),
                child: strip
                    ? Center(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: formatDuration(thread.at)),
                              if (chapter != null && chapter.isNotEmpty)
                                TextSpan(
                                  text: '    $chapter',
                                  style: TextStyle(
                                    fontSize: _px(29),
                                    fontWeight: FontWeight.w400,
                                  ),
                                ),
                            ],
                          ),
                          key: const ValueKey('tv-thread-time'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: time,
                        ),
                      )
                    // Over the head of the line, whole on the screen.
                    : Align(
                        alignment: Alignment(share * 2 - 1, 0),
                        child: Text(
                          formatDuration(thread.at),
                          key: const ValueKey('tv-thread-time'),
                          style: time,
                        ),
                      ),
              ),
              Positioned(
                left: margin,
                right: margin,
                bottom: _px(120) - _px(4),
                height: _px(8),
                child: CustomPaint(
                  painter: _LinePainter(share, [
                    for (final c in thread.chapters)
                      if (c.start > Duration.zero && all > Duration.zero)
                        c.start.inMilliseconds / all.inMilliseconds,
                  ]),
                ),
              ),
              Positioned(
                left: margin + line * share - _px(10),
                bottom: _px(120) - _px(10),
                width: _px(20),
                height: _px(20),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: PaTokens.text,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// What was passed is bright; the chapters are gaps.
class _LinePainter extends CustomPainter {
  const _LinePainter(this.share, this.chapters);

  final double share;
  final List<double> chapters;

  @override
  void paint(Canvas canvas, Size size) {
    final cuts = [0.0, ...chapters.where((c) => c > 0 && c < 1), 1.0];
    final gap = _px(4);
    for (var i = 0; i + 1 < cuts.length; i++) {
      final from = cuts[i] * size.width + (i == 0 ? 0 : gap / 2);
      final to =
          cuts[i + 1] * size.width - (i + 2 == cuts.length ? 0 : gap / 2);
      if (to <= from) continue;
      void piece(double a, double b, Color colour) {
        if (b <= a) return;
        canvas.drawRRect(
          RRect.fromLTRBR(a, 0, b, size.height, Radius.circular(size.height)),
          Paint()..color = colour,
        );
      }

      piece(from, to, const Color(0x59FFFFFF));
      piece(from, math.min(to, share * size.width), PaTokens.text);
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.share != share || !listEquals(old.chapters, chapters);
}

/// Five pictures, the chosen one large in the middle.
class _Strip extends StatefulWidget {
  const _Strip({
    required this.thread,
    required this.source,
    required this.wide,
  });

  final TvThread thread;
  final TrickplaySource source;
  final double wide;

  @override
  State<_Strip> createState() => _StripState();
}

class _StripState extends State<_Strip> {
  late List<TrickplayLoader> _loaders = _make();

  List<TrickplayLoader> _make() => [
    for (var i = 0; i < 5; i++) TrickplayLoader(widget.source),
  ];

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(_Strip old) {
    super.didUpdateWidget(old);
    if (!identical(old.source, widget.source)) {
      for (final l in _loaders) {
        l.dispose();
      }
      _loaders = _make();
    }
    _ask();
  }

  @override
  void dispose() {
    for (final l in _loaders) {
      l.dispose();
    }
    super.dispose();
  }

  Duration? _place(int i) {
    final to = widget.thread.at + widget.thread.stride * (i - 2);
    return to < Duration.zero || to > widget.thread.duration() ? null : to;
  }

  void _ask() {
    // The middle one first: it is looked at.
    for (final i in const [2, 1, 3, 0, 4]) {
      if (_place(i) case final to?) _loaders[i].request(to);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(_loaders),
    builder: (context, _) {
      if (_loaders.every((l) => l.image == null)) {
        return const SizedBox.shrink();
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 5; i++) ...[
            if (i > 0) SizedBox(width: _px(24)),
            _picture(i),
          ],
        ],
      );
    },
  );

  Widget _picture(int i) {
    final middle = i == 2;
    final l = _loaders[i];
    final size = middle ? Size(_px(416), _px(234)) : Size(_px(256), _px(144));
    final frame = l.frame, image = l.image;
    final radius = BorderRadius.circular(_px(16));
    return SizedBox.fromSize(
      key: ValueKey('tv-thread-frame-$i'),
      size: size,
      child: frame == null || image == null || _place(i) == null
          ? null
          : DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: radius,
                border: middle
                    ? Border.all(color: PaTokens.text, width: _px(4))
                    : null,
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Opacity(
                  opacity: middle ? 1 : .6,
                  child: TrickplayImage(image: image, frame: frame),
                ),
              ),
            ),
    );
  }
}
