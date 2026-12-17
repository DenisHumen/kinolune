// SPDX-License-Identifier: MPL-2.0
part of 'player_screen.dart';

/// PLAY-DSK-005: what a computer's mini window shows over the picture while
/// the mouse is in it: close, play or pause, back to the large window. The
/// window has no frame: it is moved by the picture itself. (A phone's
/// picture-in-picture window has the system's own buttons.)
class _MiniWindowControls extends StatefulWidget {
  const _MiniWindowControls({required this.state});

  final PlayerScreenState state;

  @override
  State<_MiniWindowControls> createState() => _MiniWindowControlsState();
}

class _MiniWindowControlsState extends State<_MiniWindowControls> {
  bool _inside = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final l = PaPlayerStrings.of(context);
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    Widget button(
      Key key,
      Widget sign,
      String name,
      VoidCallback onPressed, {
      double size = 36,
    }) => Semantics(
      button: true,
      label: name,
      onTap: onPressed,
      child: Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: Material(
          color: PaTokens.sunken.withValues(alpha: .72),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            excludeFromSemantics: true,
            onTap: onPressed,
            child: SizedBox.square(
              dimension: size,
              child: Center(child: sign),
            ),
          ),
        ),
      ),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _inside = true),
      onExit: (_) => setState(() => _inside = false),
      child: GestureDetector(
        key: const ValueKey('mini-window'),
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onPanStart: (_) => s.pip.drag(),
        onDoubleTap: s.leaveMiniWindow,
        child: AnimatedOpacity(
          opacity: _inside ? 1 : 0,
          duration: reduce ? Duration.zero : const Duration(milliseconds: 160),
          child: ColoredBox(
            color: const Color(0x66000000),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.topLeft,
                    child: button(
                      const ValueKey('mini-window-close'),
                      Icon(Icons.close_rounded, size: 20, color: PaTokens.text),
                      l.close,
                      s.exit,
                    ),
                  ),
                  Align(
                    alignment: Alignment.topRight,
                    child: button(
                      const ValueKey('mini-window-expand'),
                      PlayerGlyphIcon(
                        PlayerGlyph.expand,
                        size: 18,
                        color: PaTokens.text,
                      ),
                      l.miniWindowLeave,
                      s.leaveMiniWindow,
                    ),
                  ),
                  Center(
                    child: ValueListenableBuilder<EngineState>(
                      valueListenable: s.engine.state,
                      builder: (context, e, _) => button(
                        const ValueKey('mini-window-play'),
                        PlayerGlyphIcon(
                          e.playing ? PlayerGlyph.pause : PlayerGlyph.play,
                          size: 26,
                          color: PaTokens.text,
                        ),
                        e.playing ? l.pause : l.play,
                        s.togglePlay,
                        size: 56,
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: ValueListenableBuilder<EngineState>(
                      valueListenable: s.engine.state,
                      builder: (context, e, _) {
                        final all = e.duration.inMilliseconds;
                        if (all <= 0) return const SizedBox.shrink();
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            minHeight: 3,
                            value: (e.position.inMilliseconds / all).clamp(
                              0,
                              1,
                            ),
                            color: PaTokens.text,
                            backgroundColor: PaTokens.text.withValues(
                              alpha: .25,
                            ),
                          ),
                        );
                      },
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
