// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/pa_player_strings.dart';
import '../ui/focus_button.dart';
import '../ui/player_glyphs.dart';
import '../ui/tokens.dart';
import '../video/player_bar_strings.dart';
import 'artwork.dart';
import 'mini_player.dart';
import 'music_player_controller.dart';
import 'now_playing_screen.dart';
import 'playing_stage.dart';

/// The mini player at the bottom of the app (MUS-005). Hidden while the
/// queue is empty. Tapping it (OK on a remote) opens [NowPlayingScreen]
/// (or [onOpen]).
///
/// BUG-071: it can be closed — a swipe down or aside on the phone, «×» on
/// the desktop and TV — which stops the music and empties the queue; after
/// [idleHide] on pause it hides by itself and comes
/// back when the music plays again.
class NowPlayingBar extends StatefulWidget {
  const NowPlayingBar({
    super.key,
    required this.controller,
    this.onOpen,
    this.style = MiniPlayerStyle.capsule,
    this.idleHide = const Duration(minutes: 30),
    this.surface,
  });

  final MusicPlayerController controller;
  final MiniPlayerOpen? onOpen;
  final MiniPlayerStyle style;

  /// Draws the background of the bar around its content (the app's liquid
  /// glass, DSN-030); null — the player's own opaque surface.
  final MiniPlayerSurface? surface;

  /// How long the music may stay paused before the mini player hides.
  final Duration idleHide;

  @override
  State<NowPlayingBar> createState() => _NowPlayingBarState();
}

class _NowPlayingBarState extends State<NowPlayingBar> {
  Timer? _idle;
  bool _hidden = false;

  MusicPlayerController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_watchIdle);
    _watchIdle();
  }

  @override
  void didUpdateWidget(NowPlayingBar old) {
    super.didUpdateWidget(old);
    if (old.controller != controller) {
      old.controller.removeListener(_watchIdle);
      controller.addListener(_watchIdle);
      _idle?.cancel();
      _idle = null;
      _hidden = false;
      _watchIdle();
    }
  }

  @override
  void dispose() {
    controller.removeListener(_watchIdle);
    _idle?.cancel();
    super.dispose();
  }

  /// Counts [NowPlayingBar.idleHide] down while paused; playing again (or
  /// a new queue) shows the bar back.
  void _watchIdle() {
    if (controller.playing || controller.current == null) {
      _idle?.cancel();
      _idle = null;
      if (_hidden) setState(() => _hidden = false);
    } else {
      _idle ??= Timer(widget.idleHide, () {
        if (mounted) setState(() => _hidden = true);
      });
    }
  }

  void _open(BuildContext cover, BuildContext body) {
    final onOpen = widget.onOpen;
    if (onOpen != null) {
      onOpen(cover, body);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => NowPlayingScreen(controller: controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.current == null || _hidden) {
          return const SizedBox.shrink();
        }
        return Theme(
          data: PaTokens.theme,
          child: Semantics(
            container: true,
            label: PaPlayerStrings.of(context).miniPlayer,
            child: _mini(context),
          ),
        );
      },
    );
  }

  Widget _mini(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final c = controller;
    final t = c.current!;
    final d = c.duration.inMilliseconds;
    final desktop = widget.style == MiniPlayerStyle.bar;
    return MiniPlayer(
      key: const ValueKey('mini-player'),
      style: widget.style,
      surface: widget.surface,
      barKey: const ValueKey('now-playing-bar'),
      cover: CoverSwap(request: t),
      coverUri: t.artworkUri,
      coverColour: Artwork.drawnColour?.call(t),
      title: t.title,
      subtitle: c.slow
          ? PlayerBarStrings.of(context).waitingForNetwork
          : t.artist,
      progress: d <= 0 ? 0 : (c.position.inMilliseconds / d).clamp(0.0, 1.0),
      playing: c.playing && !c.slow,
      openLabel: l.openNowPlaying,
      onOpen: _open,
      closeLabel: l.close,
      onClose: c.close,
      onPlay: c.togglePlay,
      onNext: c.queue.nextPosition() == null ? null : c.next,
      before: [
        if (desktop)
          FocusIconButton(
            key: const ValueKey('bar-prev'),
            glyph: PlayerGlyph.previous,
            tooltip: l.previous,
            size: 40,
            iconSize: 20,
            onPressed: c.previous,
          ),
      ],
      play: FocusIconButton(
        key: const ValueKey('bar-play'),
        glyph: c.playing ? PlayerGlyph.pause : PlayerGlyph.play,
        tooltip: c.playing ? l.pause : l.play,
        size: 44,
        iconSize: 25,
        onPressed: c.togglePlay,
      ),
      after: [
        FocusIconButton(
          key: const ValueKey('bar-next'),
          glyph: PlayerGlyph.next,
          tooltip: l.next,
          size: 40,
          iconSize: 20,
          onPressed: c.queue.nextPosition() == null ? null : c.next,
        ),
      ],
      line: PlayingLine(
        key: const ValueKey('bar-seek'),
        position: c.position,
        duration: c.duration,
        onSeek: c.seek,
        label: t.title,
        scale: .86,
      ),
      note: c.formatLine,
      noteKey: const ValueKey('bar-format'),
    );
  }
}
