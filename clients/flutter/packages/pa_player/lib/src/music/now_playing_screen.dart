// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../engine/player_engine.dart';
import '../l10n/pa_player_strings.dart';
import '../play_request.dart';
import '../system/audio_output.dart';
import '../ui/focus_button.dart';
import '../ui/player_glyphs.dart';
import '../ui/tokens.dart';
import '../video/player_bar.dart';
import '../video/player_bar_strings.dart';
import 'artwork.dart';
import 'lyrics.dart';
import 'lyrics_view.dart';
import 'music_player_controller.dart';
import 'playing_stage.dart';
import 'queue_panel.dart';
import 'tv_queue_strip.dart';

/// What stands beside the cover.
enum _Beside { nothing, lyrics, queue }

/// Fullscreen "Now Playing" (DSN-054): the cover in the middle of the room it
/// lights ([lamp]), title and artist, the stream's format line («FLAC · 24/96
/// · bit-perfect», MUS-005), the line of time, the transport of the video
/// player with shuffle and repeat, and one quiet row: the lyrics, the system
/// output picker where the platform has one ([SystemAudioOutput]), what the
/// app adds ([tools]) and the queue with its history ([NowPlayingQueue],
/// MUS-003). The layout is [PlayingStage]'s.
///
/// The queue and the lyrics open beside the cover, one at a time; on a phone
/// the cover steps up into the corner for them. The lyrics (also the L key,
/// MUS-006) run in time with the music and open on the whole screen
/// ([LyricsFullscreen]).
class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({
    super.key,
    required this.controller,
    this.onSaveQueue,
    this.audioOutput,
    this.lyrics,
    this.showLyrics = false,
    this.tv = false,
    this.lamp,
    this.landing,
    this.route,
    this.tools = _none,
    this.activity,
  });

  /// [PlayingStage.activity].
  final Listenable? activity;

  static List<Widget> _none(PlayerBarLayout _) => const [];

  final MusicPlayerController controller;

  /// "Save as playlist" of the queue; hidden when null.
  final SaveQueueCallback? onSaveQueue;

  /// The output picker; default [SystemAudioOutput.instance]. The button
  /// is hidden where it is not [SystemAudioOutput.supported].
  final SystemAudioOutput? audioOutput;

  /// Looks up the lyrics of a track (MUS-006); no lyrics button when null.
  final LyricsLoader? lyrics;

  /// Opens with the lyrics shown.
  final bool showLyrics;

  /// Read and aimed at from the sofa.
  final bool tv;

  /// The light of the app's room; null: the page is evenly dark.
  final CoverLamp? lamp;

  /// Marks the cover as the place the touched picture lands in.
  final Widget Function(Widget cover, double radius)? landing;

  /// The app's route for the pages this one opens, with its room behind them.
  final Route<void> Function(WidgetBuilder page)? route;

  /// More buttons for the quiet row (continue on another device),
  /// in the size of its bar: [sideButton].
  final StageButtons tools;

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  LyricsSession? _session;
  late _Beside _beside = widget.showLyrics && widget.lyrics != null
      ? _Beside.lyrics
      : _Beside.nothing;

  MusicPlayerController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    final loader = widget.lyrics;
    if (loader != null) _session = LyricsSession(loader);
    controller.addListener(_onTrack);
    _onTrack();
  }

  @override
  void dispose() {
    controller.removeListener(_onTrack);
    _session?.dispose();
    for (final n in _openers.values) {
      n.dispose();
    }
    super.dispose();
  }

  /// Looks up the lyrics of the current track while they are shown.
  void _onTrack() {
    if (_beside == _Beside.lyrics) _session?.show(controller.current);
  }

  void _toggleLyrics() {
    if (_session == null) return;
    _toggle(_Beside.lyrics);
    _onTrack();
  }

  /// The buttons that open something beside the cover. The page is laid out
  /// anew then, and the remote would be on «Pause» (BUG-810).
  final _openers = {
    _Beside.lyrics: FocusNode(debugLabel: 'np-lyrics'),
    _Beside.queue: FocusNode(debugLabel: 'np-show-queue'),
  };

  void _toggle(_Beside what) {
    final shown = _beside;
    final next = shown == what ? _Beside.nothing : what;
    setState(() => _beside = next);
    // The queue takes the remote into itself.
    if (!widget.tv || next == _Beside.queue) return;
    final button = _openers[next == _Beside.nothing ? shown : next];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) button?.requestFocus();
    });
  }

  void _openFullscreen() {
    final session = _session;
    if (session == null) return;
    LyricsFullscreen.open(
      context,
      controller: controller,
      session: session,
      lamp: widget.lamp,
      tv: widget.tv,
      route: widget.route,
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    // BUG-295: the route covers the shell, which knows these keys itself.
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.gameButtonB) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.mediaPlayPause) {
      controller.togglePlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackNext) {
      controller.next();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackPrevious) {
      controller.previous();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyL && _session != null) {
      _toggleLyrics();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  SystemAudioOutput? get _output {
    final o = widget.audioOutput ?? SystemAudioOutput.instance;
    return o.supported ? o : null;
  }

  List<Widget> _transport(PaPlayerStrings l, PlayerBarLayout layout) => [
    transportButton(
      layout,
      PlayerGlyph.previous,
      key: const ValueKey('np-prev'),
      tooltip: l.previous,
      onPressed: controller.previous,
    ),
    FocusIconButton(
      key: const ValueKey('np-play'),
      glyph: controller.playing ? PlayerGlyph.pause : PlayerGlyph.play,
      tooltip: controller.playing ? l.pause : l.play,
      size: 60 * layout.scale,
      iconSize: 32 * layout.scale,
      ring: true,
      progress: _progress,
      autofocus: widget.tv,
      onPressed: controller.togglePlay,
    ),
    transportButton(
      layout,
      PlayerGlyph.next,
      key: const ValueKey('np-next'),
      tooltip: l.next,
      onPressed: controller.queue.nextPosition() == null
          ? null
          : controller.next,
    ),
  ];

  double get _progress {
    final d = controller.duration.inMilliseconds;
    return d <= 0
        ? 0
        : (controller.position.inMilliseconds / d).clamp(0.0, 1.0);
  }

  List<Widget> _modes(PaPlayerStrings l, PlayerBarLayout layout) => [
    sideButton(
      layout,
      key: const ValueKey('np-shuffle'),
      icon: Icons.shuffle_rounded,
      tooltip: controller.shuffle ? l.shuffleOn : l.shuffleOff,
      active: controller.shuffle,
      onPressed: controller.toggleShuffle,
    ),
    sideButton(
      layout,
      key: const ValueKey('np-repeat'),
      icon: controller.repeat == QueueRepeat.one
          ? Icons.repeat_one_rounded
          : Icons.repeat_rounded,
      tooltip: switch (controller.repeat) {
        QueueRepeat.off => l.repeatOff,
        QueueRepeat.all => l.repeatAll,
        QueueRepeat.one => l.repeatOne,
      },
      active: controller.repeat != QueueRepeat.off,
      onPressed: controller.cycleRepeat,
    ),
  ];

  List<Widget> _tools(PaPlayerStrings l, PlayerBarLayout layout) => [
    if (_session != null)
      sideButton(
        layout,
        key: const ValueKey('np-lyrics'),
        focusNode: _openers[_Beside.lyrics],
        icon: _beside == _Beside.lyrics
            ? Icons.lyrics_rounded
            : Icons.lyrics_outlined,
        tooltip: l.lyrics,
        active: _beside == _Beside.lyrics,
        onPressed: _toggleLyrics,
      ),
    if (_output case final o?)
      sideButton(
        layout,
        key: const ValueKey('np-output'),
        icon: Icons.speaker_group_outlined,
        tooltip: l.audioOutput,
        onPressed: o.showPicker,
      ),
    ...widget.tools(layout),
    sideButton(
      layout,
      key: const ValueKey('np-show-queue'),
      focusNode: _openers[_Beside.queue],
      icon: Icons.queue_music_rounded,
      tooltip: l.showQueue,
      active: _beside == _Beside.queue,
      onPressed: () => _toggle(_Beside.queue),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final lamp = widget.lamp;
    return Theme(
      // DSN-030: the palette in menus, sliders and dialogs; always dark.
      data: PaTokens.theme,
      // «Back» closes what is open beside the cover first, then the page.
      child: PopScope(
        canPop: _beside == _Beside.nothing,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _toggle(_beside);
        },
        child: Focus(
          // The keys work at once; no button is lit until one is aimed at.
          autofocus: !widget.tv,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: Scaffold(
            // The room of the app is behind the page when it lights it.
            backgroundColor: lamp == null ? PaTokens.bg : Colors.transparent,
            body: ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final l = PaPlayerStrings.of(context);
                final t = controller.current;
                return PlayingStage(
                  tv: widget.tv,
                  cover: CoverSwap(request: t),
                  playing:
                      (controller.playing || controller.buffering) &&
                      !controller.slow,
                  title: t?.title ?? l.nothingPlaying,
                  titleKey: const ValueKey('np-title'),
                  subtitle: [
                    t?.artist,
                    t?.album,
                  ].whereType<String>().join(' — '),
                  note: switch (controller.slow
                      ? PlayerBarStrings.of(context).waitingForNetwork
                      : controller.formatLine) {
                    final f? => _FormatLine(
                      f,
                      bitPerfect: controller.bitPerfect,
                    ),
                    null => null,
                  },
                  heading: l.nowPlaying,
                  from: controller.source?.label,
                  closeLabel: l.close,
                  line: PlayingLine(
                    position: controller.position,
                    duration: controller.duration,
                    onSeek: controller.seek,
                    label: t?.title ?? l.nothingPlaying,
                    scale: widget.tv ? 1.3 : 1,
                  ),
                  transport: (layout) => _transport(l, layout),
                  modes: (layout) => _modes(l, layout),
                  tools: (layout) => _tools(l, layout),
                  lamp: lamp == null || t == null
                      ? null
                      : (child) => lamp(t, child),
                  landing: widget.landing,
                  below: widget.tv
                      ? TvQueueStrip(controller: controller)
                      : null,
                  activity: widget.activity,
                  panel: switch (_beside) {
                    _Beside.lyrics when session != null => NowPlayingLyrics(
                      key: const ValueKey('np-lyrics-panel'),
                      controller: controller,
                      session: session,
                      onFullscreen: _openFullscreen,
                    ),
                    _Beside.queue => NowPlayingQueue(
                      tv: widget.tv,
                      controller: controller,
                      onSave: widget.onSaveQueue,
                    ),
                    _ => null,
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The cover of a track; the next one comes up over it.
class CoverSwap extends StatelessWidget {
  const CoverSwap({super.key, required this.request});

  final PlayRequest? request;

  @override
  Widget build(BuildContext context) {
    final r = request;
    return AnimatedSwitcher(
      duration: PaMotion.of(
        context,
      ).duration(const Duration(milliseconds: 420)),
      switchInCurve: Curves.easeOut,
      // The old cover stays whole under the new one: no dark moment between.
      switchOutCurve: const Threshold(0),
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      child: Artwork(
        // One album: the same cover, nothing to fade.
        key: ValueKey(
          r == null
              ? null
              : (r.artworkUri ?? '').isNotEmpty
              ? (r.artworkUri, r.album)
              : (r.album ?? r.uri),
        ),
        request: r,
        radius: 0,
      ),
    );
  }
}

/// «FLAC · 24/96 · bit-perfect» on a quiet plate; bit-perfect is lighter.
class _FormatLine extends StatelessWidget {
  const _FormatLine(this.text, {required this.bitPerfect});
  final String text;
  final bool bitPerfect;

  @override
  Widget build(BuildContext context) {
    // A plate without an outline: it is a fact, not a button (DSN-051).
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: PaTokens.sunken.withValues(alpha: .42),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(
          text,
          key: const ValueKey('np-format'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: PaTokens.text.withValues(alpha: bitPerfect ? 1 : .8),
            fontSize: 12,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
