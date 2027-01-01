// SPDX-License-Identifier: MPL-2.0
//
// What plays next on a TV (DSN-071, docs/design/tv-mode.md 10.7): a strip of
// covers under the music that plays. «Down» leads to it, «OK» plays from
// there; the name stands under the cover in focus only. The whole queue with
// its editing is the panel (queue_panel.dart).

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../play_request.dart';
import '../ui/focus_look.dart';
import '../ui/tokens.dart';
import 'artwork.dart';
import 'music_player_controller.dart';

class TvQueueStrip extends StatefulWidget {
  const TvQueueStrip({super.key, required this.controller});

  final MusicPlayerController controller;

  @override
  State<TvQueueStrip> createState() => _TvQueueStripState();
}

class _TvQueueStripState extends State<TvQueueStrip> {
  /// More of them is what the panel is for.
  static const _most = 40;

  /// By place in the strip.
  final _nodes = <FocusNode>[];

  /// The song that has the remote.
  PlayRequest? _on;
  int _place = 0;

  MusicPlayerController get controller => widget.controller;

  FocusNode _node(int i) {
    while (_nodes.length <= i) {
      _nodes.add(FocusNode(debugLabel: 'tv-queue-${_nodes.length}'));
    }
    return _nodes[i];
  }

  /// The music went on and the strip moved by a song: the remote stays on
  /// the song it was on, not on the place (BUG-768).
  @override
  void didUpdateWidget(TvQueueStrip old) {
    super.didUpdateWidget(old);
    final on = _on;
    if (on == null ||
        _place >= _nodes.length ||
        !_nodes[_place].hasPrimaryFocus) {
      return;
    }
    final next = controller.queue.ordered
        .skip(controller.queue.position + 1)
        .take(_most)
        .toList();
    if (next.isEmpty || (_place < next.length && next[_place] == on)) return;
    final to = next.indexOf(on);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node(to < 0 ? 0 : to).requestFocus();
    });
  }

  @override
  void dispose() {
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final queue = controller.queue;
    final all = queue.ordered;
    final first = queue.position + 1;
    if (first >= all.length) return const SizedBox.shrink();
    final count = (all.length - first).clamp(0, _most);
    return LayoutBuilder(
      builder: (context, box) {
        final side = box.maxWidth * (40 / 960);
        return ListView.separated(
          key: const ValueKey('tv-queue'),
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(horizontal: side),
          itemCount: count,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (_, i) => _Next(
            key: ValueKey('tv-queue-$i'),
            track: all[first + i],
            height: box.maxHeight,
            focusNode: _node(i),
            onFocus: () {
              _on = all[first + i];
              _place = i;
            },
            onPressed: () => controller.jumpTo(first + i),
          ),
        );
      },
    );
  }
}

class _Next extends StatefulWidget {
  const _Next({
    super.key,
    required this.track,
    required this.height,
    required this.focusNode,
    required this.onFocus,
    required this.onPressed,
  });

  final PlayRequest track;
  final double height;
  final FocusNode focusNode;
  final VoidCallback onFocus;
  final VoidCallback onPressed;

  @override
  State<_Next> createState() => _NextState();
}

class _NextState extends State<_Next> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    final side = widget.height * (80 / 104);
    final lit = _focused && PlayerFocusLook.of(context);
    final artist = widget.track.artist;
    return Semantics(
      button: true,
      focusable: true,
      focused: _focused,
      label: [widget.track.title, ?artist].join(', '),
      excludeSemantics: true,
      onTap: widget.onPressed,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        mouseCursor: SystemMouseCursors.click,
        onFocusChange: (v) {
          setState(() => _focused = v);
          if (v) {
            widget.onFocus();
            Scrollable.ensureVisible(
              context,
              alignment: .2,
              duration: motion.duration(const Duration(milliseconds: 220)),
              curve: Curves.easeOutCubic,
            );
          }
        },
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
          child: SizedBox(
            width: side,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedOpacity(
                  opacity: lit ? 1 : .62,
                  duration: motion.fast,
                  child: AnimatedContainer(
                    duration: motion.fast,
                    width: side,
                    height: side,
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: lit
                            ? PaTokens.focusRing
                            : PaTokens.text.withValues(alpha: 0),
                        width: 2.5,
                      ),
                    ),
                    child: Artwork(request: widget.track, radius: 8),
                  ),
                ),
                if (lit)
                  Positioned(
                    left: 0,
                    top: side + 5,
                    // Longer than its cover: nothing else stands there.
                    width: 320,
                    child: Text(
                      [widget.track.title, ?artist].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(
                        color: PaTokens.text,
                        fontSize: 12.5,
                        height: 1.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
