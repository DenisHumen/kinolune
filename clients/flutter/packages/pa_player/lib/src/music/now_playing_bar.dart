// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../l10n/pa_player_strings.dart';
import '../ui/focus_button.dart';
import '../ui/scrubber.dart';
import '../ui/tokens.dart';
import 'artwork.dart';
import 'music_player_controller.dart';
import 'now_playing_screen.dart';

/// Paints the background of the mini player under [child], clipped to
/// [radius] ([NowPlayingBar.surface]).
typedef MiniPlayerSurface = Widget Function(Widget child, BorderRadius radius);

/// [child] (an InkWell) on [surface], or on the player's opaque surface.
Widget _onSurface(MiniPlayerSurface? surface, BorderRadius r, Widget child) =>
    surface == null
    ? Material(color: PaTokens.surface, child: child)
    : surface(Material(type: MaterialType.transparency, child: child), r);

/// How the mini player looks (MUS-005, research 01 §4.11).
enum MiniPlayerStyle {
  /// Phone: a capsule floating above the tab bar.
  capsule,

  /// Desktop and tablet: a bar along the bottom with the transport, the
  /// seek bar and its times.
  bar,

  /// TV: a compact plate; the remote focuses it, OK opens Now Playing.
  tv,
}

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
  final VoidCallback? onOpen;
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

  void _open(BuildContext context) {
    final onOpen = widget.onOpen;
    if (onOpen != null) {
      onOpen();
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
            child: switch (widget.style) {
              MiniPlayerStyle.capsule => _Capsule(
                surface: widget.surface,
                controller: controller,
                onOpen: () => _open(context),
              ),
              MiniPlayerStyle.bar => _DesktopBar(
                surface: widget.surface,
                controller: controller,
                onOpen: () => _open(context),
              ),
              MiniPlayerStyle.tv => _TvPlate(
                surface: widget.surface,
                controller: controller,
                onOpen: () => _open(context),
              ),
            },
          ),
        );
      },
    );
  }
}

TextStyle get _timeStyle => TextStyle(
  color: PaTokens.textSecondary,
  fontSize: 11,
  fontFeatures: [FontFeature.tabularFigures()],
);

double _fraction(MusicPlayerController c) {
  final d = c.duration.inMilliseconds;
  return d <= 0 ? 0.0 : (c.position.inMilliseconds / d).clamp(0.0, 1.0);
}

class _Titles extends StatelessWidget {
  const _Titles({required this.controller});
  final MusicPlayerController controller;

  @override
  Widget build(BuildContext context) {
    final t = controller.current!;
    // The mini player keeps its height: its lines grow up to 1.3x with the
    // system text size, the full size is on Now Playing (QA-009).
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            t.title,
            key: const ValueKey('bar-title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: PaTokens.text,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (t.artist != null)
            Text(
              t.artist!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: PaTokens.textSecondary, fontSize: 13),
            ),
        ],
      ),
    );
  }
}

/// Play/pause of the mini player.
class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.controller});
  final MusicPlayerController controller;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    return FocusIconButton(
      key: const ValueKey('bar-play'),
      icon: controller.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      tooltip: controller.playing ? l.pause : l.play,
      size: 44,
      onPressed: controller.togglePlay,
    );
  }
}

class _NextButton extends StatelessWidget {
  const _NextButton({required this.controller, this.size = 44});
  final MusicPlayerController controller;
  final double size;

  @override
  Widget build(BuildContext context) => FocusIconButton(
    key: const ValueKey('bar-next'),
    icon: Icons.skip_next_rounded,
    tooltip: PaPlayerStrings.of(context).next,
    size: size,
    onPressed: controller.queue.nextPosition() == null ? null : controller.next,
  );
}

/// «×»: stops the music and hides the mini player (BUG-071).
class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.controller, this.size = 40});
  final MusicPlayerController controller;
  final double size;

  @override
  Widget build(BuildContext context) => FocusIconButton(
    key: const ValueKey('bar-close'),
    icon: Icons.close_rounded,
    tooltip: PaPlayerStrings.of(context).close,
    size: size,
    onPressed: controller.close,
  );
}

/// A fling faster than this (logical px/s) closes the capsule (BUG-071).
const _closeFling = 300.0;

/// Phone: a capsule above the tab bar with the progress along its bottom.
/// A swipe down or aside closes it (BUG-071).
class _Capsule extends StatelessWidget {
  const _Capsule({
    required this.controller,
    required this.onOpen,
    this.surface,
  });
  final MusicPlayerController controller;
  final VoidCallback onOpen;
  final MiniPlayerSurface? surface;

  @override
  Widget build(BuildContext context) {
    void fling(double? v) {
      if (v != null && v.abs() >= _closeFling) controller.close();
    }

    return GestureDetector(
      key: const ValueKey('mini-player-swipe'),
      onVerticalDragEnd: (d) {
        final v = d.primaryVelocity;
        if (v != null && v > 0) fling(v);
      },
      onHorizontalDragEnd: (d) => fling(d.primaryVelocity),
      child: ClipRRect(
        key: const ValueKey('mini-player-capsule'),
        borderRadius: BorderRadius.circular(32),
        child: _onSurface(
          surface,
          BorderRadius.circular(32),
          InkWell(
            key: const ValueKey('now-playing-bar'),
            onTap: onOpen,
            child: SizedBox(
              height: 64,
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 6, 0),
                    child: Row(
                      children: [
                        Artwork(
                          request: controller.current,
                          size: 48,
                          radius: 24,
                        ),
                        const SizedBox(width: 12),
                        Expanded(child: _Titles(controller: controller)),
                        _PlayButton(controller: controller),
                        _NextButton(controller: controller),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 24,
                    right: 24,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: _fraction(controller),
                      minHeight: 2,
                      backgroundColor: PaTokens.track,
                      color: PaTokens.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Desktop: artwork and titles, the transport over a seek bar with its
/// times, and the format of the stream.
class _DesktopBar extends StatelessWidget {
  const _DesktopBar({
    required this.controller,
    required this.onOpen,
    this.surface,
  });
  final MusicPlayerController controller;
  final VoidCallback onOpen;
  final MiniPlayerSurface? surface;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final format = controller.formatLine;
    return ClipRRect(
      key: const ValueKey('mini-player-bar'),
      borderRadius: BorderRadius.circular(14),
      child: _onSurface(
        surface,
        BorderRadius.circular(14),
        InkWell(
          key: const ValueKey('now-playing-bar'),
          onTap: onOpen,
          child: SizedBox(
            height: 84,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: LayoutBuilder(
                builder: (context, c) {
                  final roomy = c.maxWidth >= 720;
                  return Row(
                    children: [
                      Artwork(request: controller.current, size: 52, radius: 6),
                      const SizedBox(width: 12),
                      if (roomy)
                        SizedBox(
                          width: 220,
                          child: _Titles(controller: controller),
                        )
                      else
                        Expanded(child: _Titles(controller: controller)),
                      if (roomy) ...[
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  FocusIconButton(
                                    key: const ValueKey('bar-prev'),
                                    icon: Icons.skip_previous_rounded,
                                    tooltip: l.previous,
                                    size: 40,
                                    onPressed: controller.previous,
                                  ),
                                  _PlayButton(controller: controller),
                                  _NextButton(controller: controller, size: 40),
                                ],
                              ),
                              // A one-line seek bar: the times beside
                              // the bar, not under it (the bar is short).
                              Row(
                                children: [
                                  Text(
                                    formatDuration(controller.position),
                                    key: const ValueKey('bar-elapsed'),
                                    style: _timeStyle,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Scrubber(
                                      key: const ValueKey('bar-seek'),
                                      position: controller.position,
                                      duration: controller.duration,
                                      onSeek: controller.seek,
                                      height: 4,
                                      showTimes: false,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    formatDuration(controller.duration),
                                    style: _timeStyle,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        SizedBox(
                          width: 160,
                          child: format == null
                              ? null
                              : Text(
                                  format,
                                  key: const ValueKey('bar-format'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    color: controller.bitPerfect
                                        ? PaTokens.accent
                                        : PaTokens.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                        ),
                      ] else ...[
                        _PlayButton(controller: controller),
                        _NextButton(controller: controller),
                      ],
                      FocusIconButton(
                        key: const ValueKey('bar-open'),
                        icon: Icons.keyboard_arrow_up_rounded,
                        tooltip: l.openNowPlaying,
                        size: 40,
                        onPressed: onOpen,
                      ),
                      _CloseButton(controller: controller),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// TV: a compact plate. The remote focuses the plate itself (white ring,
/// slight zoom, tvOS style); OK opens Now Playing, play/pause on the
/// remote plays and pauses.
class _TvPlate extends StatefulWidget {
  const _TvPlate({
    required this.controller,
    required this.onOpen,
    this.surface,
  });
  final MusicPlayerController controller;
  final VoidCallback onOpen;
  final MiniPlayerSurface? surface;

  @override
  State<_TvPlate> createState() => _TvPlateState();
}

class _TvPlateState extends State<_TvPlate> {
  bool _focused = false;

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.mediaPlayPause ||
        k == LogicalKeyboardKey.mediaPlay ||
        k == LogicalKeyboardKey.mediaPause) {
      widget.controller.togglePlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackNext) {
      widget.controller.next();
      return KeyEventResult.handled;
    }
    // OK on the remote (DPAD_CENTER), whatever shortcuts the app has.
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA) {
      widget.onOpen();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final l = PaPlayerStrings.of(context);
    // «×» beside the plate: D-pad right reaches it (BUG-071).
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: _plate(c, l)),
        const SizedBox(width: 8),
        _CloseButton(controller: c, size: 44),
      ],
    );
  }

  Widget _plate(MusicPlayerController c, PaPlayerStrings l) {
    return Focus(
      onKeyEvent: _onKey,
      skipTraversal: true,
      child: FocusableActionDetector(
        key: const ValueKey('now-playing-bar'),
        onFocusChange: (f) => setState(() => _focused = f),
        mouseCursor: SystemMouseCursors.click,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onOpen();
              return null;
            },
          ),
        },
        child: Semantics(
          button: true,
          label: l.openNowPlaying,
          child: GestureDetector(
            onTap: widget.onOpen,
            child: AnimatedScale(
              scale: _focused ? PaMotion.of(context).scale(1.06) : 1.0,
              duration: const Duration(milliseconds: 150),
              child: _tvSurface(
                AnimatedContainer(
                  key: const ValueKey('mini-player-tv'),
                  duration: const Duration(milliseconds: 150),
                  // Taller with the TV's large font size (QA-009).
                  constraints: const BoxConstraints(minHeight: 72),
                  padding: const EdgeInsets.fromLTRB(10, 10, 16, 10),
                  decoration: BoxDecoration(
                    color: _focused
                        ? PaTokens.focusRing
                        : (widget.surface == null
                              ? PaTokens.glassStrong
                              : Colors.transparent),
                    borderRadius: BorderRadius.circular(PaTokens.radius),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Artwork(request: c.current, size: 52, radius: 8),
                      const SizedBox(width: 12),
                      Flexible(
                        child: _TvTitles(controller: c, focused: _focused),
                      ),
                      const SizedBox(width: 12),
                      Icon(
                        c.playing
                            ? Icons.equalizer_rounded
                            : Icons.pause_rounded,
                        key: const ValueKey('tv-state'),
                        color: _focused ? PaTokens.bg : PaTokens.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The plate on the app's surface (glass), when it gives one.
  Widget _tvSurface(Widget plate) {
    final surface = widget.surface;
    return surface == null
        ? plate
        : surface(plate, BorderRadius.circular(PaTokens.radius));
  }
}

class _TvTitles extends StatelessWidget {
  const _TvTitles({required this.controller, required this.focused});
  final MusicPlayerController controller;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final t = controller.current!;
    final fg = focused ? PaTokens.bg : PaTokens.text;
    final fg2 = focused ? PaTokens.bg : PaTokens.textSecondary;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          t.title,
          key: const ValueKey('bar-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: fg,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (t.artist != null)
          Text(
            t.artist!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: fg2, fontSize: 13),
          ),
        const SizedBox(height: 6),
        SizedBox(
          width: 160,
          child: LinearProgressIndicator(
            value: _fraction(controller),
            minHeight: 2,
            backgroundColor: focused ? const Color(0x33000000) : PaTokens.track,
            color: fg,
          ),
        ),
      ],
    );
  }
}
