// SPDX-License-Identifier: MPL-2.0
//
// The next episode on a TV (DSN-068, docs/design/tv-mode.md 10.5): one
// capsule with a frame of the episode, what it is, and the ring that counts
// down. It has the focus all that time: «OK» starts it, «Back» puts it away.

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

import '../../ui/focus_look.dart';
import '../../ui/tokens.dart';
import '../player_prompts.dart' show PromptEntrance;

double _px(double pixels) => pixels / 2;

class TvNextCapsule extends StatefulWidget {
  const TvNextCapsule({
    super.key,
    required this.heading,
    required this.title,
    required this.said,
    required this.onPressed,
    this.picture,
    this.progress,
    this.takesFocus = true,
  });

  final String heading;
  final String title;

  /// For a screen reader, with the seconds.
  final String said;
  final VoidCallback onPressed;
  final Widget? picture;

  /// 0..1 of the countdown; null: nothing counts.
  final double? progress;
  final bool takesFocus;

  @override
  State<TvNextCapsule> createState() => _TvNextCapsuleState();
}

class _TvNextCapsuleState extends State<TvNextCapsule> {
  final _node = FocusNode(debugLabel: 'tv-next');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    if (!widget.takesFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node.requestFocus();
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lit = _focused && PlayerFocusLook.of(context);
    final radius = BorderRadius.circular(_px(48));
    TextStyle words(double size, FontWeight weight) => TextStyle(
      fontSize: _px(size),
      height: 1.2,
      fontWeight: weight,
      color: PaTokens.text,
    );
    return PromptEntrance(
      child: Semantics(
        button: true,
        focusable: true,
        focused: _focused,
        label: widget.said,
        excludeSemantics: true,
        onTap: widget.onPressed,
        child: FocusableActionDetector(
          focusNode: _node,
          mouseCursor: SystemMouseCursors.click,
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
            child: AnimatedContainer(
              duration: PaMotion.of(context).fast,
              constraints: BoxConstraints(minHeight: _px(160)),
              foregroundDecoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: lit
                      ? PaTokens.focusRing
                      : PaTokens.text.withValues(alpha: .2),
                  width: lit ? 3 : 1,
                ),
              ),
              decoration: BoxDecoration(
                color: PaTokens.sunken,
                borderRadius: radius,
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  if (widget.picture case final picture?)
                    Positioned.fill(child: picture),
                  // The words read on any frame.
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            PaTokens.sunken.withValues(alpha: .86),
                            PaTokens.sunken.withValues(alpha: .5),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(minHeight: _px(160)),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: _px(32),
                        vertical: _px(16),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.heading,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: words(31, FontWeight.w700),
                                ),
                                SizedBox(height: _px(4)),
                                Text(
                                  widget.title,
                                  key: const ValueKey('up-next-title'),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: words(25, FontWeight.w400),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(width: _px(24)),
                          SizedBox.square(
                            dimension: _px(96),
                            child: PaMoonRing(
                              progress: widget.progress,
                              active: lit,
                              child: Center(
                                child: Icon(
                                  Icons.play_arrow_rounded,
                                  size: _px(48),
                                  color: PaTokens.text,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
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
